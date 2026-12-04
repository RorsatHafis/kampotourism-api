#!/usr/bin/env bash
# Installs one release of the API on the VPS. Runs ON THE SERVER as root; normally started by
# deploy.sh from a workstation, but it can also be run by hand.
#
#   1. checks the JAR (and its SHA-256 when given) and the environment file (check-env.sh)
#   2. takes a database backup (backup.sh) and stops here if that fails: nothing is changed
#   3. copies the JAR to /opt/kampotourism/releases/ and points current.jar at it
#   4. restarts the service and waits until /actuator/health reports UP (database included)
#   5. on failure: prints the last log lines and how to roll back (rollback.sh); it does not
#      roll back by itself and it never touches the database beyond the backup in step 2
#
# Flyway runs any new migration when the new version starts (after the backup in step 2).
#
# Usage:
#   sudo /opt/kampotourism/bin/install-release.sh --jar PATH [--sha256 HEX] [--release ID]
#        [--env-file PATH] [--health-timeout SECONDS] [--keep N] [--dry-run]
#
#   --jar PATH              the application JAR to install
#   --sha256 HEX            expected checksum; the install stops when it differs
#   --release ID            release name (default: UTC time), letters/digits/._- only
#   --health-timeout S      how long to wait for a healthy start (default 180)
#   --keep N                release JARs to keep, at least 2 (default 5); current and previous are always kept
#   --dry-run               run every check, change nothing
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

jar=""
expected_sha=""
release=$(date -u +%Y%m%d%H%M%S)
env_file=$KT_ENV_FILE_DEFAULT
health_timeout=180
keep=5
dry_run=0

while (($#)); do
    case $1 in
        --jar) jar=${2:?--jar needs a path}; shift 2 ;;
        --sha256) expected_sha=${2:?--sha256 needs a value}; shift 2 ;;
        --release) release=${2:?--release needs a name}; shift 2 ;;
        --env-file) env_file=${2:?--env-file needs a path}; shift 2 ;;
        --health-timeout) health_timeout=${2:?--health-timeout needs seconds}; shift 2 ;;
        --keep) keep=${2:?--keep needs a number}; shift 2 ;;
        --dry-run) dry_run=1; shift ;;
        -h | --help) sed -n '2,26p' "$0"; exit 0 ;;
        *) kt_die "unknown option: $1 (see --help)" ;;
    esac
done

((dry_run)) || kt_require_root
[[ -n $jar ]] || kt_die "--jar is required"
[[ -f $jar ]] || kt_die "JAR not found: $jar"
[[ $release =~ ^[A-Za-z0-9._-]{1,80}$ ]] || kt_die "--release may only contain letters, digits, '.', '_' and '-'"
[[ $health_timeout =~ ^[0-9]+$ ]] || kt_die "--health-timeout must be a number of seconds"
if [[ ! $keep =~ ^[0-9]+$ ]] || ((keep < 2)); then kt_die "--keep must be a number >= 2"; fi

releases_dir="$KT_BASE/releases"
target="$releases_dir/kampotourism-api-$release.jar"
current_link="$KT_BASE/current.jar"
previous_link="$KT_BASE/previous.jar"

# --- 1. Checks -------------------------------------------------------------------------------
kt_log "Release $release"
[[ $(head -c 2 "$jar") == PK ]] || kt_die "$jar is not a JAR file"
actual_sha=$(sha256sum "$jar" | cut -d' ' -f1)
if [[ -n $expected_sha ]]; then
    [[ ${expected_sha,,} == "$actual_sha" ]] || kt_die "SHA-256 mismatch: expected $expected_sha, got $actual_sha. Nothing was changed."
    kt_log "SHA-256 verified: $actual_sha"
else
    kt_warn "no --sha256 given; the JAR's SHA-256 is $actual_sha"
fi
[[ ! -e $target ]] || kt_die "$target already exists; choose another --release"

"$here/check-env.sh" --env-file "$env_file" || kt_die "the environment file has problems (see above). Nothing was changed."
kt_read_env "$env_file"
app_url=$(kt_app_url)

if ! systemctl cat "$KT_SERVICE" >/dev/null 2>&1; then
    kt_die "the systemd unit $KT_SERVICE is not installed (see DP-CLOUD-DEPLOYMENT.md, step 9)"
fi
previous_target=$(kt_link_target "$current_link")
kt_log "Currently active: ${previous_target:-none (first install)}"

if ((dry_run)); then
    kt_log "Dry run: checks passed. Would back up the database, install $target,"
    kt_log "point $current_link at it, restart $KT_SERVICE and wait up to ${health_timeout}s for $app_url/actuator/health."
    exit 0
fi

# --- 2. Backup (mandatory) -------------------------------------------------------------------
kt_log "Backing up the database before the update"
"$here/backup.sh" --env-file "$env_file" --label "pre-$release" ||
    kt_die "the backup failed, so the update was stopped. Nothing was changed."

# --- 3. Install and switch -------------------------------------------------------------------
install -d -m 755 -o root -g root "$KT_BASE" "$releases_dir"
install -m 644 -o root -g root "$jar" "$target.partial"
mv -f "$target.partial" "$target"
ln -sfn "$target" "$current_link.new"
mv -Tf "$current_link.new" "$current_link"
if [[ -n $previous_target && -f $previous_target && $previous_target != "$target" ]]; then
    ln -sfn "$previous_target" "$previous_link.new"
    mv -Tf "$previous_link.new" "$previous_link"
fi
printf '%s install %s sha256=%s\n' "$(date -u +%FT%TZ)" "$release" "$actual_sha" >> "$KT_BASE/releases.log"
kt_log "current.jar -> $target"

# --- 4. Restart and health check -------------------------------------------------------------
kt_log "Restarting $KT_SERVICE (Flyway applies new migrations during startup)"
systemctl restart "$KT_SERVICE"
if ! kt_wait_healthy "$app_url" "$health_timeout"; then
    echo
    kt_warn "the new release did not become healthy within ${health_timeout}s. Last log lines:"
    journalctl -u "$KT_SERVICE" -n 60 --no-pager || true
    echo
    if [[ -n $previous_target ]]; then
        kt_warn "to return to the previous release run:  sudo $KT_BASE/bin/rollback.sh"
    fi
    kt_warn "the pre-update database backup is in $KT_BACKUP_DIR_DEFAULT/db (label pre-$release)"
    exit 1
fi
kt_log "Healthy: $app_url/actuator/health reports UP"

# --- 5. Keep the newest releases -------------------------------------------------------------
current_target=$(kt_link_target "$current_link")
kept_previous=$(kt_link_target "$previous_link")
mapfile -t old < <(find "$releases_dir" -maxdepth 1 -type f -name 'kampotourism-api-*.jar' -printf '%T@ %p\n' |
    sort -rn | cut -d' ' -f2- | tail -n +"$((keep + 1))")
for file in "${old[@]}"; do
    [[ $file == "$current_target" || $file == "$kept_previous" ]] && continue
    rm -f -- "$file"
    kt_log "removed old release $(basename "$file")"
done
kt_log "Done. Check the public address too: curl -fsS https://api.tourskh.com/actuator/health"
