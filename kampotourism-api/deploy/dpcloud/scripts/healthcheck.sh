#!/usr/bin/env bash
# Free, local monitoring for the VPS. Read-only: it checks and reports, it never restarts or
# changes anything. Run by kampotourism-healthcheck.timer every 5 minutes; results go to the
# journal:  journalctl -t kampotourism-healthcheck   (failures also show in: systemctl --failed)
#
# Checks: service running, /actuator/health UP (includes the database), Nginx running, disk
# space, available memory, age of the newest database backup, TLS certificate expiry.
#
# Usage: sudo /opt/kampotourism/bin/healthcheck.sh [--env-file PATH] [--domain NAME]
# Exit status: 0 = all fine, 1 = at least one problem.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

env_file=$KT_ENV_FILE_DEFAULT
domain=api.tourskh.com
disk_limit=85      # percent used
memory_floor=10    # percent available
backup_max_age=26  # hours
cert_min_days=14

while (($#)); do
    case $1 in
        --env-file) env_file=${2:?--env-file needs a path}; shift 2 ;;
        --domain) domain=${2:?--domain needs a name}; shift 2 ;;
        -h | --help) sed -n '2,10p' "$0"; exit 0 ;;
        *) kt_die "unknown option: $1 (see --help)" ;;
    esac
done

problems=0
problem() { printf 'PROBLEM: %s\n' "$*"; problems=$((problems + 1)); }

app_url=http://127.0.0.1:8080
if [[ -r $env_file ]]; then
    kt_read_env "$env_file"
    app_url=$(kt_app_url)
fi

systemctl is-active --quiet "$KT_SERVICE" || problem "$KT_SERVICE is not running ($(systemctl is-active "$KT_SERVICE" || true))"
body=$(curl -fsS --max-time 10 "$app_url/actuator/health" 2>/dev/null || true)
[[ $body == *'"status":"UP"'* ]] || problem "$app_url/actuator/health is not UP (response: ${body:-none})"
if systemctl list-unit-files nginx.service >/dev/null 2>&1; then
    systemctl is-active --quiet nginx || problem "nginx is not running"
fi

for path in / "$KT_STATE_DIR" "$KT_BACKUP_DIR_DEFAULT"; do
    [[ -e $path ]] || continue
    used=$(df --output=pcent "$path" | tail -1 | tr -dc '0-9')
    ((used < disk_limit)) || problem "disk for $path is ${used}% full"
done

available=$(awk '/^MemAvailable:/ {a=$2} /^MemTotal:/ {t=$2} END {printf "%d", a * 100 / t}' /proc/meminfo)
((available >= memory_floor)) || problem "only ${available}% of memory is available"

if [[ -d $KT_BACKUP_DIR_DEFAULT/db ]]; then
    newest=$(find "$KT_BACKUP_DIR_DEFAULT/db" -maxdepth 1 -name 'kampotourism-*.dump' -printf '%T@\n' | sort -rn | head -1)
    if [[ -z $newest ]]; then
        problem "no database backup found in $KT_BACKUP_DIR_DEFAULT/db"
    else
        age_hours=$(((EPOCHSECONDS - ${newest%.*}) / 3600))
        ((age_hours <= backup_max_age)) || problem "newest database backup is ${age_hours} hours old"
    fi
fi

cert=/etc/letsencrypt/live/$domain/fullchain.pem
if [[ -r $cert ]]; then
    if ! openssl x509 -checkend $((cert_min_days * 86400)) -noout -in "$cert" >/dev/null; then
        problem "TLS certificate for $domain expires within $cert_min_days days (check: systemctl list-timers certbot*)"
    fi
fi

if ((problems)); then
    printf '%d problem(s) found\n' "$problems"
    exit 1
fi
echo "all checks passed"
