#!/usr/bin/env bash
# Deploys a built JAR to the DP CLOUD VPS. Runs on YOUR WORKSTATION (Linux, macOS or Git Bash).
# It only works on a server prepared as in DP-CLOUD-DEPLOYMENT.md (steps 1-10), and it never
# changes anything without an explicit confirmation.
#
#   1. checks the JAR locally and computes its SHA-256
#   2. --dry-run stops here: it prints the plan without contacting the server
#   3. connects read-only and shows which server it reached (host name, OS, installed scripts)
#   4. asks you to type the host name (or takes --yes)
#   5. uploads the JAR to a private temporary folder on the server and runs
#      sudo /opt/kampotourism/bin/install-release.sh there (backup, switch, restart, health check)
#
# Usage:
#   deploy/dpcloud/scripts/deploy.sh --host HOST [--user USER] [--port PORT] [--identity KEY]
#        [--jar PATH] [--release ID] [--dry-run] [--yes]
#
#   --host HOST       the VPS: an address, DNS name or ~/.ssh/config alias (required, no default)
#   --user USER       SSH user with sudo rights (default: from ~/.ssh/config or your local user)
#   --port PORT       SSH port (default: from ~/.ssh/config or 22)
#   --identity KEY    SSH private key file
#   --jar PATH        JAR to deploy (default: the single target/kampotourism-api-*.jar)
#   --release ID      release name (default: UTC time + git commit)
#   --dry-run         check locally and print the plan; do not connect
#   --yes             skip the typed confirmation (sudo may still ask for your password)
#
# Build first:  mvn -B clean verify   (from kampotourism-api/)
set -euo pipefail

project_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
remote_bin=/opt/kampotourism/bin

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '==> %s\n' "$*"; }

host=""
user=""
port=""
identity=""
jar=""
release=""
dry_run=0
assume_yes=0

while (($#)); do
    case $1 in
        --host) host=${2:?--host needs a value}; shift 2 ;;
        --user) user=${2:?--user needs a value}; shift 2 ;;
        --port) port=${2:?--port needs a value}; shift 2 ;;
        --identity) identity=${2:?--identity needs a key file}; shift 2 ;;
        --jar) jar=${2:?--jar needs a path}; shift 2 ;;
        --release) release=${2:?--release needs a name}; shift 2 ;;
        --dry-run) dry_run=1; shift ;;
        --yes) assume_yes=1; shift ;;
        -h | --help) sed -n '2,27p' "$0"; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done

# --- 1. Local checks -------------------------------------------------------------------------
[[ -n $host ]] || die "--host is required: name the server explicitly"
[[ $host =~ ^[A-Za-z0-9._:-]+$ ]] || die "--host may only contain letters, digits, '.', '-', '_' and ':'"
[[ -z $user || $user =~ ^[a-z_][a-z0-9_-]*$ ]] || die "--user is not a valid user name"
[[ -z $port || $port =~ ^[0-9]{1,5}$ ]] || die "--port must be a number"
[[ -z $identity || -f $identity ]] || die "identity file not found: $identity"

if [[ -z $jar ]]; then
    shopt -s nullglob
    candidates=("$project_dir"/target/kampotourism-api-*.jar)
    shopt -u nullglob
    ((${#candidates[@]} == 1)) || die "expected exactly one target/kampotourism-api-*.jar (found ${#candidates[@]}); build with 'mvn -B clean verify' or pass --jar"
    jar=${candidates[0]}
fi
[[ -f $jar ]] || die "JAR not found: $jar"
[[ $(head -c 2 "$jar") == PK ]] || die "$jar is not a JAR file"

if command -v sha256sum >/dev/null; then
    sha=$(sha256sum "$jar" | cut -d' ' -f1)
else
    sha=$(shasum -a 256 "$jar" | cut -d' ' -f1)
fi

if [[ -z $release ]]; then
    release=$(date -u +%Y%m%d%H%M%S)
    if commit=$(git -C "$project_dir" rev-parse --short HEAD 2>/dev/null); then
        release="$release-$commit"
        if [[ -n $(git -C "$project_dir" status --porcelain -- src pom.xml 2>/dev/null) ]]; then
            release="$release-dirty"
            printf 'WARNING: src/ or pom.xml has uncommitted changes; the JAR may not match commit %s\n' "$commit" >&2
        fi
    fi
fi
[[ $release =~ ^[A-Za-z0-9._-]{1,80}$ ]] || die "--release may only contain letters, digits, '.', '_' and '-'"

ssh_opts=(-o ConnectTimeout=15)
[[ -n $port ]] && ssh_opts+=(-p "$port")
[[ -n $identity ]] && ssh_opts+=(-i "$identity")
scp_opts=(-o ConnectTimeout=15)
[[ -n $port ]] && scp_opts+=(-P "$port")
[[ -n $identity ]] && scp_opts+=(-i "$identity")
dest=${user:+$user@}$host

cat <<EOF

  Target server : $dest${port:+ (SSH port $port)}
  JAR           : $jar
  Size          : $(wc -c < "$jar" | tr -d ' ') bytes
  SHA-256       : $sha
  Release name  : $release
  On the server : sudo $remote_bin/install-release.sh --jar <upload> --sha256 $sha --release $release
                  (database backup first, then switch, restart and health check)

EOF

# --- 2. Dry run ------------------------------------------------------------------------------
if ((dry_run)); then
    log "Dry run: the server was not contacted. Commands that would run:"
    printf '    ssh %s %s %s\n' "${ssh_opts[*]}" "$dest" "'hostname; os-release; test -x $remote_bin/install-release.sh'"
    printf '    ssh %s %s %s\n' "${ssh_opts[*]}" "$dest" "'mktemp -d /tmp/kampotourism-upload.XXXXXXXX'"
    printf '    scp %s %s %s\n' "${scp_opts[*]}" "$jar" "$dest:<upload dir>/kampotourism-api.jar"
    printf '    ssh -t %s %s %s\n' "${ssh_opts[*]}" "$dest" "'sudo $remote_bin/install-release.sh --jar <upload dir>/kampotourism-api.jar --sha256 $sha --release $release'"
    printf '    ssh %s %s %s\n' "${ssh_opts[*]}" "$dest" "'rm -rf <upload dir>'"
    exit 0
fi

# --- 3. Identify the server (read-only) ------------------------------------------------------
log "Connecting to $dest (read-only) to identify it"
# shellcheck disable=SC2016  # expanded on the server, not here
probe=$(ssh "${ssh_opts[@]}" "$dest" '
    printf "host name : %s\n" "$(hostname -f 2>/dev/null || hostname)"
    . /etc/os-release 2>/dev/null && printf "system    : %s\n" "$PRETTY_NAME"
    printf "addresses : %s\n" "$(hostname -I 2>/dev/null)"
    if test -x '"$remote_bin"'/install-release.sh; then echo "scripts   : installed"; else echo "scripts   : MISSING"; fi
    if test -f /etc/systemd/system/kampotourism-api.service; then echo "service   : installed"; else echo "service   : MISSING"; fi
    printf "current   : %s\n" "$(basename "$(readlink -f /opt/kampotourism/current.jar 2>/dev/null)" 2>/dev/null)"
') || die "could not connect to $dest"
printf '%s\n' "$probe" | sed 's/^/    /'
[[ $probe == *"scripts   : installed"* ]] || die "$remote_bin/install-release.sh is not on this server; prepare it first (DP-CLOUD-DEPLOYMENT.md)"
[[ $probe == *"service   : installed"* ]] || die "the kampotourism-api service is not installed on this server (DP-CLOUD-DEPLOYMENT.md, step 9)"

# --- 4. Confirm ------------------------------------------------------------------------------
if ((!assume_yes)); then
    [[ -t 0 ]] || die "no terminal to confirm on; re-run with --yes to confirm explicitly"
    read -r -p "Deploy release $release to the server above? Type the host name ($host) to continue: " answer
    [[ $answer == "$host" ]] || die "not confirmed; nothing was changed"
fi

# --- 5. Upload and install -------------------------------------------------------------------
upload_dir=$(ssh "${ssh_opts[@]}" "$dest" 'mktemp -d /tmp/kampotourism-upload.XXXXXXXX') || die "could not create an upload folder"
[[ $upload_dir =~ ^/tmp/kampotourism-upload\.[A-Za-z0-9]{8}$ ]] || die "unexpected upload folder name from the server"
# shellcheck disable=SC2029  # $upload_dir is meant to expand here; it was validated above
cleanup() { ssh "${ssh_opts[@]}" "$dest" "rm -rf '$upload_dir'" || printf 'WARNING: remove %s on the server by hand\n' "$upload_dir" >&2; }
trap cleanup EXIT

log "Uploading the JAR"
scp "${scp_opts[@]}" "$jar" "$dest:$upload_dir/kampotourism-api.jar" || die "upload failed; nothing was changed"

log "Installing on the server (sudo may ask for your password)"
if ssh -t "${ssh_opts[@]}" "$dest" "sudo $remote_bin/install-release.sh --jar '$upload_dir/kampotourism-api.jar' --sha256 $sha --release $release"; then
    log "Release $release is live on $dest."
    log "Check from outside too: curl -fsS https://api.tourskh.com/actuator/health"
else
    die "the installation reported a problem (see above). To go back: ssh to the server and run sudo $remote_bin/rollback.sh"
fi
