#!/usr/bin/env bash
# Validates the production environment file before the API is started or updated.
# Read-only: it changes nothing and never prints a secret value (only variable names).
#
# Usage (on the server):
#   sudo /opt/kampotourism/bin/check-env.sh [--env-file PATH] [--workdir PATH] [--skip-permissions]
#
#   --env-file PATH       file to check (default /etc/kampotourism/kampotourism.env)
#   --workdir PATH        the service's working directory, checked for a stray .env
#                         (default /var/lib/kampotourism)
#   --skip-permissions    do not check owner and mode (only for testing a copy off the server)
#
# Exit status: 0 = usable (warnings may remain), 1 = at least one problem must be fixed first.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

env_file=$KT_ENV_FILE_DEFAULT
workdir=$KT_STATE_DIR
check_permissions=1

while (($#)); do
    case $1 in
        --env-file) env_file=${2:?--env-file needs a path}; shift 2 ;;
        --workdir) workdir=${2:?--workdir needs a path}; shift 2 ;;
        --skip-permissions) check_permissions=0; shift ;;
        -h | --help) sed -n '2,14p' "$0"; exit 0 ;;
        *) kt_die "unknown option: $1 (see --help)" ;;
    esac
done

errors=0
warnings=0
fail() { printf '  FAIL  %s\n' "$*"; errors=$((errors + 1)); }
warn() { printf '  WARN  %s\n' "$*"; warnings=$((warnings + 1)); }
ok() { printf '  ok    %s\n' "$*"; }

printf 'Checking %s\n' "$env_file"
[[ -f $env_file ]] || kt_die "environment file not found: $env_file"

# --- File ------------------------------------------------------------------------------------
if ((check_permissions)); then
    read -r mode owner group < <(stat -c '%a %U %G' "$env_file")
    if [[ $mode == 600 || $mode == 400 ]] && [[ $owner == root ]]; then
        ok "permissions $mode $owner:$group"
    else
        fail "permissions are $mode $owner:$group; run: sudo chown root:root $env_file && sudo chmod 600 $env_file"
    fi
fi
if grep -q $'\r' "$env_file"; then
    fail "Windows line endings (CRLF); run: sudo sed -i 's/\\r\$//' $env_file"
fi
if grep -Eq '^[[:space:]]*export[[:space:]]' "$env_file"; then
    fail "'export' is not allowed in a systemd environment file; use plain KEY=value lines"
fi

kt_read_env "$env_file"

known_keys=(SPRING_PROFILES_ACTIVE SERVER_ADDRESS PORT JAVA_TOOL_OPTIONS DB_URL DB_USER DB_PASSWORD
    DB_POOL_MAX_SIZE DB_POOL_MIN_IDLE SERVER_MAX_THREADS JWT_SECRET ADMIN_EMAIL ADMIN_PASSWORD
    CORS_ALLOWED_ORIGINS MEDIA_STORAGE MEDIA_DIR PUBLIC_BASE_URL CLOUDINARY_CLOUD_NAME
    CLOUDINARY_API_KEY CLOUDINARY_API_SECRET CLOUDINARY_FOLDER)
known=" ${known_keys[*]} "
for key in "${!KT_ENV[@]}"; do
    if [[ ${KT_ENV[$key]} =~ \<[A-Za-z0-9_]+\> ]]; then
        fail "$key still contains a <PLACEHOLDER> from the template"
    fi
    if [[ $known != *" $key "* && $key != LOGGING_LEVEL_* ]]; then
        warn "$key is not a variable this application reads (typo?)"
    fi
done

# --- Runtime ---------------------------------------------------------------------------------
profiles=$(kt_env SPRING_PROFILES_ACTIVE)
if [[ ",$profiles," == *,prod,* ]]; then ok "SPRING_PROFILES_ACTIVE includes prod"
else fail "SPRING_PROFILES_ACTIVE must include prod"; fi

addr=$(kt_env SERVER_ADDRESS)
if kt_is_local_host "$addr"; then ok "SERVER_ADDRESS is loopback ($addr): only Nginx can reach the app"
else fail "SERVER_ADDRESS must be 127.0.0.1: the app trusts X-Forwarded-For, so it must not be reachable except through Nginx"; fi

port=$(kt_env PORT)
if [[ -z $port ]]; then ok "PORT not set (8080)"
elif [[ $port =~ ^[0-9]+$ ]] && ((port >= 1024 && port <= 65535)); then ok "PORT=$port"
else fail "PORT must be a number from 1024 to 65535 (the service user cannot bind lower ports)"; fi

jto=$(kt_env JAVA_TOOL_OPTIONS)
if [[ $jto == *-Xmx* ]]; then ok "JAVA_TOOL_OPTIONS sets a heap limit"
else warn "JAVA_TOOL_OPTIONS has no -Xmx; the JVM will size its heap from the VPS memory"; fi

# --- Database --------------------------------------------------------------------------------
db_url=$(kt_env DB_URL)
if [[ -z $db_url ]]; then
    fail "DB_URL is required"
elif [[ $db_url != jdbc:postgresql://* ]]; then
    fail "DB_URL must start with jdbc:postgresql://"
else
    (kt_parse_jdbc_url "$db_url") 2>/dev/null || fail "DB_URL cannot be parsed (expected jdbc:postgresql://host[:port]/database[?options])"
    if (kt_parse_jdbc_url "$db_url") 2>/dev/null; then
        kt_parse_jdbc_url "$db_url"
        if kt_jdbc_param user >/dev/null || kt_jdbc_param password >/dev/null; then
            fail "DB_URL contains user= or password=; use DB_USER and DB_PASSWORD (the URL is logged at startup)"
        fi
        sslmode=$(kt_jdbc_param sslmode || true)
        if kt_is_local_host "$KT_DB_HOST"; then
            ok "DB_URL: PostgreSQL on this server, database $KT_DB_NAME"
        else
            case $sslmode in
                verify-full | verify-ca) ok "DB_URL: remote host $KT_DB_HOST, database $KT_DB_NAME, TLS with certificate check ($sslmode)" ;;
                require) warn "DB_URL uses sslmode=require: encrypted but the server certificate is not checked; prefer verify-full" ;;
                *) fail "DB_URL points to a remote host ($KT_DB_HOST) without sslmode=require/verify-ca/verify-full" ;;
            esac
        fi
    fi
fi
for key in DB_USER DB_PASSWORD; do
    if [[ -n $(kt_env "$key") ]]; then ok "$key is set"; else fail "$key is required"; fi
done

pool_max=$(kt_env DB_POOL_MAX_SIZE)
pool_min=$(kt_env DB_POOL_MIN_IDLE)
if [[ -n $pool_max && ! $pool_max =~ ^[1-9][0-9]*$ ]]; then fail "DB_POOL_MAX_SIZE must be a positive number"; fi
if [[ -n $pool_min && ! $pool_min =~ ^[0-9]+$ ]]; then fail "DB_POOL_MIN_IDLE must be a number"; fi
if [[ $pool_max =~ ^[0-9]+$ && $pool_min =~ ^[0-9]+$ ]] && ((pool_min > pool_max)); then
    fail "DB_POOL_MIN_IDLE ($pool_min) is larger than DB_POOL_MAX_SIZE ($pool_max)"
fi
threads=$(kt_env SERVER_MAX_THREADS)
if [[ -n $threads && ! $threads =~ ^[1-9][0-9]*$ ]]; then fail "SERVER_MAX_THREADS must be a positive number"; fi

# --- Security --------------------------------------------------------------------------------
jwt=$(kt_env JWT_SECRET)
jwt_bytes=$(printf '%s' "$jwt" | wc -c)
jwt_bytes=$((jwt_bytes))
if ((jwt_bytes >= 32)); then ok "JWT_SECRET is set ($jwt_bytes bytes)"
else fail "JWT_SECRET must be at least 32 bytes; generate one with: openssl rand -base64 48"; fi

admin_email=$(kt_env ADMIN_EMAIL)
admin_password=$(kt_env ADMIN_PASSWORD)
if [[ -n $admin_password ]]; then
    if ((${#admin_password} < 12)); then
        fail "ADMIN_PASSWORD must be at least 12 characters (the app refuses to start otherwise)"
    else
        warn "ADMIN_PASSWORD is set: it is only used while no admin exists; remove it after the first login"
    fi
    [[ -n $admin_email ]] || fail "ADMIN_PASSWORD is set but ADMIN_EMAIL is empty"
elif [[ -n $admin_email ]]; then
    warn "ADMIN_EMAIL is set without ADMIN_PASSWORD (fine for an existing database, where both are ignored)"
fi

# --- Web -------------------------------------------------------------------------------------
cors=$(kt_env CORS_ALLOWED_ORIGINS)
if [[ -z $cors ]]; then
    fail "CORS_ALLOWED_ORIGINS is required (e.g. https://tourskh.com)"
else
    IFS=',' read -r -a origins <<< "$cors"
    for origin in "${origins[@]}"; do
        origin=${origin//[[:space:]]/}
        if [[ $origin == *'*'* ]]; then fail "CORS origin '$origin': wildcards are not allowed"
        elif [[ $origin =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then ok "CORS origin $origin"
        elif [[ $origin =~ ^http://(localhost|127\.0\.0\.1)(:[0-9]+)?$ ]]; then warn "CORS origin $origin is a development address"
        elif [[ $origin == */ ]]; then fail "CORS origin '$origin' must not end with /"
        else fail "CORS origin '$origin' must be https://host (scheme and host only)"; fi
    done
fi

# --- Images ----------------------------------------------------------------------------------
storage=$(kt_env MEDIA_STORAGE)
media_dir=$(kt_env MEDIA_DIR)
case $storage in
    cloudinary)
        ok "MEDIA_STORAGE=cloudinary (must match the current production server)"
        for key in CLOUDINARY_CLOUD_NAME CLOUDINARY_API_KEY CLOUDINARY_API_SECRET; do
            [[ -n $(kt_env "$key") ]] || fail "$key is required with MEDIA_STORAGE=cloudinary"
        done
        ;;
    local)
        ok "MEDIA_STORAGE=local (must match the current production server; back up MEDIA_DIR)"
        base=$(kt_env PUBLIC_BASE_URL)
        if [[ $base =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then ok "PUBLIC_BASE_URL=$base"
        else fail "PUBLIC_BASE_URL must be the public https:// address of the API, without a trailing / (image URLs are built from it)"; fi
        ;;
    "") fail "MEDIA_STORAGE must be set explicitly to local or cloudinary (to match production)" ;;
    *) fail "MEDIA_STORAGE must be local or cloudinary" ;;
esac
# The systemd unit makes the file system read-only except the state directory and /tmp.
if [[ -z $media_dir ]]; then
    fail "MEDIA_DIR is required (e.g. $KT_STATE_DIR/media)"
elif [[ $media_dir != /* ]]; then
    fail "MEDIA_DIR must be an absolute path"
elif [[ $media_dir == "$KT_STATE_DIR"/* ]]; then
    ok "MEDIA_DIR is inside $KT_STATE_DIR (writable by the service)"
elif [[ $storage != local && $media_dir == /tmp/* ]]; then
    ok "MEDIA_DIR is a scratch folder in the service's private /tmp"
else
    fail "MEDIA_DIR must be inside $KT_STATE_DIR: the service cannot write anywhere else (ProtectSystem=strict)"
fi

# --- Working directory -----------------------------------------------------------------------
for stray in "$workdir/.env" "$workdir/.env.properties"; do
    if [[ -e $stray ]]; then
        fail "$stray exists: the app reads it at startup (application.yml imports ./.env), so settings would come from two places; remove it"
    fi
done

echo
if ((errors)); then
    printf 'Result: %d problem(s), %d warning(s). Fix the problems before starting the API.\n' "$errors" "$warnings"
    exit 1
fi
printf 'Result: OK, %d warning(s).\n' "$warnings"
