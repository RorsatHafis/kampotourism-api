# shellcheck shell=bash
# Shared helpers for the DP CLOUD server scripts. Sourced by the other scripts, never run directly.
# Nothing here prints a secret value.
# shellcheck disable=SC2034  # the variables below are used by the scripts that source this file

KT_ENV_FILE_DEFAULT=/etc/kampotourism/kampotourism.env
KT_BASE=/opt/kampotourism
KT_STATE_DIR=/var/lib/kampotourism
KT_BACKUP_DIR_DEFAULT=/var/backups/kampotourism
KT_SERVICE=kampotourism-api

kt_log()  { printf '==> %s\n' "$*"; }
kt_warn() { printf 'WARNING: %s\n' "$*" >&2; }
kt_die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

kt_require_root() {
    [[ ${EUID:-$(id -u)} -eq 0 ]] || kt_die "run this as root (sudo $0 ...)"
}

# Reads a systemd-style environment file (KEY=value per line) into the associative array KT_ENV.
# The file is parsed, never sourced, so nothing in it is executed.
declare -gA KT_ENV=()
kt_read_env() {
    local file=$1 line key value n=0
    [[ -f $file ]] || kt_die "environment file not found: $file"
    [[ -r $file ]] || kt_die "cannot read $file (run with sudo)"
    KT_ENV=()
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        line=${line%$'\r'}
        [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
        if [[ $line =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            key=${BASH_REMATCH[1]}
            value=${BASH_REMATCH[2]}
            # systemd removes one pair of surrounding quotes; do the same.
            if [[ $value =~ ^\"(.*)\"$ || $value =~ ^\'(.*)\'$ ]]; then
                value=${BASH_REMATCH[1]}
            fi
            KT_ENV[$key]=$value
        else
            kt_die "$file line $n is not in KEY=value form (line not shown, it may hold a secret)"
        fi
    done < "$file"
}

# Prints the value of a variable read by kt_read_env ("" when missing).
kt_env() { printf '%s' "${KT_ENV[$1]-}"; }

# Splits DB_URL (jdbc:postgresql://host[:port]/db[?k=v&...]) into
# KT_DB_HOST, KT_DB_PORT, KT_DB_NAME and KT_DB_PARAMS.
kt_parse_jdbc_url() {
    local url=$1 rest hostport
    [[ $url == jdbc:postgresql://* ]] || kt_die "DB_URL must start with jdbc:postgresql://"
    rest=${url#jdbc:postgresql://}
    KT_DB_PARAMS=""
    if [[ $rest == *\?* ]]; then
        KT_DB_PARAMS=${rest#*\?}
        rest=${rest%%\?*}
    fi
    [[ $rest == */* ]] || kt_die "DB_URL has no database name"
    hostport=${rest%%/*}
    KT_DB_NAME=${rest#*/}
    [[ $hostport != *,* ]] || kt_die "DB_URL with several hosts is not supported by these scripts"
    if [[ $hostport =~ ^\[([0-9A-Fa-f:]+)\](:([0-9]+))?$ ]]; then
        KT_DB_HOST=${BASH_REMATCH[1]}
        KT_DB_PORT=${BASH_REMATCH[3]:-5432}
    elif [[ $hostport =~ ^([A-Za-z0-9._-]+)(:([0-9]+))?$ ]]; then
        KT_DB_HOST=${BASH_REMATCH[1]}
        KT_DB_PORT=${BASH_REMATCH[3]:-5432}
    else
        kt_die "cannot read the host and port from DB_URL"
    fi
    [[ $KT_DB_NAME =~ ^[A-Za-z0-9_.-]+$ ]] || kt_die "cannot read the database name from DB_URL"
}

# Prints the value of one query parameter of DB_URL; returns 1 when it is absent.
kt_jdbc_param() {
    local -a parts=()
    local p
    IFS='&' read -r -a parts <<< "$KT_DB_PARAMS"
    for p in "${parts[@]}"; do
        if [[ ${p%%=*} == "$1" ]]; then
            printf '%s' "${p#*=}"
            return 0
        fi
    done
    return 1
}

# Prints the file a release symlink points to, or nothing when the link does not exist.
kt_link_target() {
    if [[ -L $1 && -e $1 ]]; then readlink -f "$1"; fi
}

kt_is_local_host() {
    [[ $1 == 127.0.0.1 || $1 == localhost || $1 == ::1 ]]
}

# Address and port the app listens on, from the environment file.
kt_app_url() {
    local addr port
    addr=$(kt_env SERVER_ADDRESS)
    port=$(kt_env PORT)
    [[ -z $addr || $addr == 0.0.0.0 ]] && addr=127.0.0.1
    [[ $addr == *:* ]] && addr="[$addr]"
    printf 'http://%s:%s' "$addr" "${port:-8080}"
}

# Waits until /actuator/health (which includes the database check) reports UP.
kt_wait_healthy() {
    local base=$1 timeout=$2 body deadline
    deadline=$((SECONDS + timeout))
    while ((SECONDS < deadline)); do
        if systemctl is-failed --quiet "$KT_SERVICE"; then
            return 1
        fi
        body=$(curl -fsS --max-time 5 "$base/actuator/health" 2>/dev/null || true)
        if [[ $body == *'"status":"UP"'* ]]; then
            return 0
        fi
        sleep 3
    done
    return 1
}

# Asks the operator to type a word to continue. Fails when there is no terminal to ask on.
kt_confirm() {
    local word=$1 prompt=$2 answer
    [[ -t 0 ]] || kt_die "confirmation needed but there is no terminal; pass --yes to confirm explicitly"
    read -r -p "$prompt Type '$word' to continue: " answer
    [[ $answer == "$word" ]] || kt_die "not confirmed; nothing was changed"
}
