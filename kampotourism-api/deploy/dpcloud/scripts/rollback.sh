#!/usr/bin/env bash
# Switches the API back to an earlier release JAR and restarts it. Runs ON THE SERVER as root.
# It does NOT change the database. Migrations are additive; an older release ignores newer ones
# (Flyway's default), so it normally runs on the newer schema. If it cannot, restore a backup:
# see "Restore" in DP-CLOUD-OPERATIONS.md (a separate, manual decision).
#
# Usage:
#   sudo /opt/kampotourism/bin/rollback.sh [--to RELEASE_JAR] [--list] [--yes] [--dry-run]
#        [--health-timeout SECONDS] [--env-file PATH]
#
#   (no option)        go back to previous.jar (the release active before the last install)
#   --to FILE          go to this JAR in /opt/kampotourism/releases/ (name or full path)
#   --list             list the installed releases and exit
#   --yes              do not ask for confirmation
#   --dry-run          show what would happen, change nothing
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

to=""
assume_yes=0
dry_run=0
list=0
health_timeout=180
env_file=$KT_ENV_FILE_DEFAULT

while (($#)); do
    case $1 in
        --to) to=${2:?--to needs a release JAR}; shift 2 ;;
        --list) list=1; shift ;;
        --yes) assume_yes=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        --health-timeout) health_timeout=${2:?--health-timeout needs seconds}; shift 2 ;;
        --env-file) env_file=${2:?--env-file needs a path}; shift 2 ;;
        -h | --help) sed -n '2,16p' "$0"; exit 0 ;;
        *) kt_die "unknown option: $1 (see --help)" ;;
    esac
done
[[ $health_timeout =~ ^[0-9]+$ ]] || kt_die "--health-timeout must be a number of seconds"

releases_dir="$KT_BASE/releases"
current_link="$KT_BASE/current.jar"
previous_link="$KT_BASE/previous.jar"
current=$(kt_link_target "$current_link")

if ((list)); then
    previous=$(kt_link_target "$previous_link")
    find "$releases_dir" -maxdepth 1 -type f -name 'kampotourism-api-*.jar' -printf '%T@ %p\n' | sort -rn | cut -d' ' -f2- |
        while read -r file; do
            mark="  "
            [[ $file == "$current" ]] && mark="* "
            [[ $file == "$previous" ]] && mark="< "
            printf '%s%s\n' "$mark" "$(basename "$file")"
        done
    echo "(* = current, < = previous)"
    exit 0
fi

((dry_run)) || kt_require_root

if [[ -n $to ]]; then
    [[ $to == */* ]] || to="$releases_dir/$to"
    target=$(readlink -f "$to" 2>/dev/null || true)
    [[ $target == "$releases_dir"/kampotourism-api-*.jar ]] || kt_die "$to is not a release in $releases_dir (see --list)"
else
    target=$(kt_link_target "$previous_link")
    [[ -n $target ]] || kt_die "there is no previous release to go back to (see --list, then --to)"
fi
[[ -f $target ]] || kt_die "release file not found: $target"
[[ $target != "$current" ]] || kt_die "$(basename "$target") is already the current release"

kt_log "Current release: ${current:+$(basename "$current")}"
kt_log "Roll back to:    $(basename "$target")"
kt_log "The database is not changed."

if ((dry_run)); then
    kt_log "Dry run: nothing was changed."
    exit 0
fi
((assume_yes)) || kt_confirm rollback "Switch $KT_SERVICE to $(basename "$target") and restart it?"

kt_read_env "$env_file"
app_url=$(kt_app_url)

ln -sfn "$target" "$current_link.new"
mv -Tf "$current_link.new" "$current_link"
if [[ -n $current && -f $current ]]; then
    ln -sfn "$current" "$previous_link.new"
    mv -Tf "$previous_link.new" "$previous_link"
fi
printf '%s rollback to %s\n' "$(date -u +%FT%TZ)" "$(basename "$target")" >> "$KT_BASE/releases.log"

systemctl restart "$KT_SERVICE"
if kt_wait_healthy "$app_url" "$health_timeout"; then
    kt_log "Healthy on $(basename "$target")."
else
    kt_warn "$(basename "$target") did not become healthy. Last log lines:"
    journalctl -u "$KT_SERVICE" -n 60 --no-pager || true
    kt_warn "If the log shows a Flyway/schema error, follow \"Restore\" in DP-CLOUD-OPERATIONS.md."
    exit 1
fi
