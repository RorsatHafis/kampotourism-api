#!/usr/bin/env bash
# Backs up the API's PostgreSQL database (pg_dump, custom format) and, when MEDIA_STORAGE=local,
# the uploaded images. Read-only towards the database: it never changes or deletes data there.
#
# Usage (on the server, as root):
#   sudo /opt/kampotourism/bin/backup.sh [--label NAME] [--dest DIR] [--keep-days N]
#                                        [--env-file PATH] [--dry-run]
#
#   --label NAME      added to the file names, e.g. daily, pre-20261204-abc1234 (default: manual)
#   --dest DIR        backup folder (default /var/backups/kampotourism, created with mode 700)
#   --keep-days N     after a successful backup, delete this script's own backup files older
#                     than N days from DIR (default 14; 0 keeps everything)
#   --env-file PATH   where DB_URL, DB_USER, DB_PASSWORD, MEDIA_* are read from
#                     (default /etc/kampotourism/kampotourism.env)
#   --dry-run         show what would be backed up, without connecting or writing anything
#
# Needs pg_dump with a major version >= the database server's (it refuses older ones).
# Files: DIR/db/kampotourism-<UTC time>-<label>.dump (+ .sha256), DIR/media/media-<time>-<label>.tar.gz
# Restore: see "Restore" in DP-CLOUD-OPERATIONS.md (always into a NEW database first).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

env_file=$KT_ENV_FILE_DEFAULT
dest=$KT_BACKUP_DIR_DEFAULT
label=manual
keep_days=14
dry_run=0

while (($#)); do
    case $1 in
        --label) label=${2:?--label needs a name}; shift 2 ;;
        --dest) dest=${2:?--dest needs a folder}; shift 2 ;;
        --keep-days) keep_days=${2:?--keep-days needs a number}; shift 2 ;;
        --env-file) env_file=${2:?--env-file needs a path}; shift 2 ;;
        --dry-run) dry_run=1; shift ;;
        -h | --help) sed -n '2,21p' "$0"; exit 0 ;;
        *) kt_die "unknown option: $1 (see --help)" ;;
    esac
done

[[ $label =~ ^[A-Za-z0-9._-]{1,64}$ ]] || kt_die "--label may only contain letters, digits, '.', '_' and '-'"
[[ $keep_days =~ ^[0-9]+$ ]] || kt_die "--keep-days must be a number"
[[ $dest == /* ]] || kt_die "--dest must be an absolute path"
((dry_run)) || kt_require_root

kt_read_env "$env_file"
db_url=$(kt_env DB_URL)
db_user=$(kt_env DB_USER)
[[ -n $db_url ]] || kt_die "DB_URL is not set in $env_file"
[[ -n $db_user ]] || kt_die "DB_USER is not set in $env_file"
kt_parse_jdbc_url "$db_url"

# Map the JDBC TLS settings to libpq (pg_dump) settings.
sslmode=$(kt_jdbc_param sslmode || true)
sslrootcert=$(kt_jdbc_param sslrootcert || true)
if [[ -z $sslmode ]]; then
    kt_is_local_host "$KT_DB_HOST" && sslmode=disable || sslmode=require
fi
if [[ $sslmode == verify-* && -z $sslrootcert ]]; then
    # The JVM checks the certificate against Java's trust store; libpq 16+ uses the OS store this way.
    sslrootcert=system
fi

storage=$(kt_env MEDIA_STORAGE)
media_dir=$(kt_env MEDIA_DIR)
stamp=$(date -u +%Y%m%dT%H%M%SZ)
db_file="$dest/db/kampotourism-$stamp-$label.dump"
media_file="$dest/media/media-$stamp-$label.tar.gz"

kt_log "Database: $KT_DB_NAME on $KT_DB_HOST:$KT_DB_PORT as $db_user (sslmode=$sslmode)"
kt_log "Database backup file: $db_file"
if [[ $storage == local ]]; then
    kt_log "Images: MEDIA_STORAGE=local, archiving $media_dir to $media_file"
else
    kt_log "Images: MEDIA_STORAGE=${storage:-cloudinary}, stored outside this server, not archived here"
fi
((keep_days > 0)) && kt_log "Retention: delete this script's backups older than $keep_days days in $dest"

if ((dry_run)); then
    kt_log "Dry run: nothing was contacted or written."
    exit 0
fi

command -v pg_dump >/dev/null || kt_die "pg_dump is not installed (apt install postgresql-client-<server major version>)"
command -v pg_restore >/dev/null || kt_die "pg_restore is not installed"

umask 077
install -d -m 700 "$dest" "$dest/db" "$dest/media"

cleanup() { rm -f "$db_file.partial" "$media_file.partial"; }
trap cleanup EXIT

# The password goes to pg_dump through its environment only: never on the command line or in output.
(
    PGPASSWORD=$(kt_env DB_PASSWORD)
    export PGPASSWORD PGSSLMODE=$sslmode PGCONNECT_TIMEOUT=15
    if [[ -n $sslrootcert ]]; then export PGSSLROOTCERT=$sslrootcert; fi
    exec pg_dump --format=custom --compress=6 --no-password \
        --host="$KT_DB_HOST" --port="$KT_DB_PORT" --username="$db_user" --dbname="$KT_DB_NAME" \
        --file="$db_file.partial"
) || kt_die "pg_dump failed (see the message above); no backup was written"

# A dump that pg_restore cannot list is not a backup.
pg_restore --list "$db_file.partial" >/dev/null || kt_die "the dump could not be read back; it was discarded"
mv "$db_file.partial" "$db_file"
(cd "$dest/db" && sha256sum "$(basename "$db_file")" > "$(basename "$db_file").sha256")
kt_log "Database backup OK: $db_file ($(du -h "$db_file" | cut -f1))"

if [[ $storage == local ]]; then
    if [[ -d $media_dir ]]; then
        tar -C "$(dirname "$media_dir")" -czf "$media_file.partial" "$(basename "$media_dir")"
        mv "$media_file.partial" "$media_file"
        kt_log "Images backup OK: $media_file ($(du -h "$media_file" | cut -f1))"
    else
        kt_warn "MEDIA_DIR $media_dir does not exist yet; no image archive written"
    fi
fi

if ((keep_days > 0)); then
    find "$dest/db" "$dest/media" -maxdepth 1 -type f -mtime +"$keep_days" \
        \( -name 'kampotourism-*.dump' -o -name 'kampotourism-*.dump.sha256' -o -name 'media-*.tar.gz' \) \
        -print -delete | sed 's/^/    removed old backup: /'
fi

kt_log "Copy the new files off this server as well (see DP-CLOUD-OPERATIONS.md, Backups)."
