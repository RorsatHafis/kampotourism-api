# Deploying Kampotourism API to a Daun Penh Cloud (DP CLOUD) VPS

This is the plan and the kit for running the API on a DP CLOUD VPS behind `api.tourskh.com`.
**Nothing has been deployed with it yet.** Every step that touches the server, DNS or data is
marked and needs someone with that access, and an explicit decision, to run it.

Day-to-day work after go-live (logs, backups, restore, monitoring, updates) is in
[DP-CLOUD-OPERATIONS.md](DP-CLOUD-OPERATIONS.md). The free Render + Neon + Cloudinary setup
stays documented in [DEPLOY.md](DEPLOY.md); it is unaffected by this kit.

Markers used below:

| Marker | Meaning |
|---|---|
| **[server]** | runs on the VPS, needs SSH and sudo |
| **[panel]** | done in the DP CLOUD customer panel or with DP CLOUD support |
| **[DNS]** | changes public DNS; affects every visitor; needs the domain owner's approval |
| **[data]** | reads or writes production data; needs approval and a fresh backup |
| **[confirm]** | can lock you out or cause downtime if done wrong; follow the order given |

## 1. What runs today (checked from outside, 4 Dec 2026)

| Fact | Evidence |
|---|---|
| `api.tourskh.com` resolves to `208.122.29.148` | public DNS |
| That address belongs to **Daun Penh Data Center Co., Ltd.** (range 208.122.29.0/24, KH) | APNIC RDAP |
| It answers with `Server: Caddy` (Caddy terminates HTTPS), not Nginx | response headers |
| It allows CORS from `https://tourskh.com` | CORS preflight |
| Its data differs from the Render instance (e.g. slug `bokormountain` vs `bokor`) | public API |
| `tourskh.com` (frontend) is on a different DP address, `157.10.72.3` | public DNS |
| The frontend's production build calls `https://api.tourskh.com` | frontend `.env.production` |
| `kampotourism-api.onrender.com` is a separate Render service (Cloudflare in front) | headers |

**Not known** (find out before step 8; none of it can be seen from outside):

- who administers `208.122.29.148`, and whether it is a VPS you control;
- which database the live API uses (on that server, DP Managed Database, Neon, or other),
  its PostgreSQL major version, and which Flyway version it is at;
- its `MEDIA_STORAGE` mode. The public responses on 4 Dec 2026 contained only external demo
  image links, so uploaded images (Cloudinary vs. local disk) could not be identified;
- its OS, size and how the app is started there.

**Consequences.** The live database is the authoritative copy of production data. The new VPS
must not be pointed at an empty database and then put into DNS. Do not assume that
`208.122.29.148` is the new VPS's IP. If that server *is* the target, read section 4 again
before installing anything on it: Caddy already uses ports 80/443 there.

## 2. Architecture

```
visitor / admin browser
        │  HTTPS 443 (HTTP 80 only redirects and serves ACME challenges)
        ▼
 Nginx  ── TLS (Let's Encrypt), 8 MB body limit, login rate limit, sets X-Forwarded-*
        │  http://127.0.0.1:8080  (loopback only)
        ▼
 kampotourism-api.service ── java -jar /opt/kampotourism/current.jar (user kampotourism)
        │                         config: /etc/kampotourism/kampotourism.env (600 root)
        ├──► PostgreSQL (same VPS on 127.0.0.1, or a TLS connection to a managed database)
        └──► images: Cloudinary, or /var/lib/kampotourism/media (served at /media/**)
```

**Chosen: a plain JAR under systemd, with Nginx in front.** No Docker on the VPS.

| | JAR + systemd (chosen) | Docker / Compose |
|---|---|---|
| Moving parts | Java 21 from Ubuntu, one unit file | Docker engine, images, registry or on-server builds |
| Memory on a 2 GB VPS | JVM only | JVM plus the Docker daemon |
| Logs, restarts, limits | journald and systemd directly | through Docker, then systemd |
| Sandboxing | systemd hardening (read-only system, no privileges, private /tmp) | container isolation |
| Rollback | switch a symlink to the previous JAR | switch the image tag |
| Firewall surprises | none | Docker publishes ports past `ufw` unless bound to 127.0.0.1 |
| Fits the existing Dockerfile | no, but it keeps serving Render | yes |

The JAR approach is simpler to run on one small VPS and is easier to inspect. Docker becomes
worth it only with several services or several servers. The existing `Dockerfile` and
`render.yaml` stay as they are for Render.

**Why Nginx and not Caddy.** Both work. Nginx is in Ubuntu's main archive, is configured
explicitly here (headers, limits, rate limit), and certbot manages its certificate. The live
server uses Caddy. If whoever runs it prefers Caddy, the requirements to keep are listed in
section 9, and the same app setup applies.

### Files in this kit

| File | Goes to (on the VPS) | Purpose |
|---|---|---|
| `.env.production.example` | `/etc/kampotourism/kampotourism.env` (600 root:root) | configuration template, placeholders only |
| `deploy/dpcloud/systemd/kampotourism-api.service` | `/etc/systemd/system/` | the API service, hardened |
| `deploy/dpcloud/systemd/kampotourism-backup.{service,timer}` | `/etc/systemd/system/` | daily backup |
| `deploy/dpcloud/systemd/kampotourism-healthcheck.{service,timer}` | `/etc/systemd/system/` | 5-minute health and resource check |
| `deploy/dpcloud/nginx/api.tourskh.com.http-only.conf` | `/etc/nginx/sites-available/api.tourskh.com.conf` | first stage: ACME challenge only |
| `deploy/dpcloud/nginx/api.tourskh.com.conf` | same path, replacing it | final HTTPS reverse proxy |
| `deploy/dpcloud/scripts/*.sh` (except `deploy.sh`) | `/opt/kampotourism/bin/` (755 root) | check-env, backup, install-release, rollback, healthcheck, lib |
| `deploy/dpcloud/scripts/deploy.sh` | stays on your workstation | uploads a JAR and runs install-release |

Every script has `--help`. The ones that change anything have `--dry-run`, ask for a typed
confirmation (or an explicit `--yes`), and stop at the first failed check. None of them
deletes or rewrites database data. The only deletions are the scripts' own old release JARs and
old backup files (with retention settings).

## 3. VPS requirements

| | Recommended | Minimum | Verified? |
|---|---|---|---|
| OS | Ubuntu Server 24.04 LTS | 22.04 LTS | **Assumption**: offered by DP CLOUD; the real VPS OS is unknown |
| CPU / RAM, database elsewhere | 2 vCPU / 2 GB | 1 vCPU / 2 GB + 2 GB swap | not verified (no VPS exists yet) |
| CPU / RAM, PostgreSQL on the VPS | 2 vCPU / 4 GB | 1 vCPU / 2 GB + 2 GB swap | not verified |
| Disk | 40 GB NVMe | 20 GB | not verified; backups and local images need room |
| Java | OpenJDK 21 JRE (`openjdk-21-jre-headless`) | same | matches the build (Java 21) |
| Public IPv4 | 1 static address | same | **placeholder `<VPS_IPV4>`**; IPv6 `<VPS_IPV6>` optional |
| Inbound ports | 22 (or your SSH port), 80, 443 | same | |

Memory budget at the minimum size: JVM heap 512 MB + ~250 MB JVM overhead, PostgreSQL ~250 MB
with default settings, Nginx and the OS ~300 MB. Maven never runs on the server.

DP CLOUD VPS plans as listed on dpdatacenter.com on 4 Dec 2026 (prices can change; check before
ordering; **ordering is your decision**): Startup Pro 1 vCPU / 2 GB / 20 GB, Challenger
2 vCPU / 2 GB / 40 GB, Leader 2 vCPU / 4 GB / 60 GB, Boss 4 vCPU / 8 GB / 100 GB. All list
Ubuntu LTS images, root access and anti-DDoS. VPS backups are a separate product; ask support.

## 4. Database strategy

**Do not move the database unless there is a reason.** Answer these first:

1. Where is the live database? (Ask whoever runs `208.122.29.148`, or read its configuration.)
2. Will that database still exist after the move? (If it lives on a server being retired: no.)
3. Can the new VPS reach it over TLS with acceptable latency?

| Situation | Choice | Data movement |
|---|---|---|
| Live DB is a managed service that stays (DP Managed DB, Neon, ...) | **A. Keep it.** Point `DB_URL` at it with `sslmode=verify-full` (or `require` until the CA is set up) | none |
| Live DB is on the server being retired, budget matters | **B. PostgreSQL on the new VPS**, listening on 127.0.0.1 only | one dump and restore |
| Live DB is on the server being retired, you want managed backups/HA | **C. DP Managed Database (PostgreSQL)** | one dump and restore |

Recommendation: **A** when it applies, because nothing moves. Otherwise **B**: lowest latency, no
extra cost, simplest network (no public database port). Its weak points are single-server risk
and do-it-yourself backups, covered by the backup timer and off-server copies in
DP-CLOUD-OPERATIONS.md. Choose **C** if you want the provider to run backups and failover. DP
CLOUD listed (4 Dec 2026) PostgreSQL plans from Starter (1 GB storage, 25 connections, USD 4.99
per month) upward, with daily backups, point-in-time recovery and SSL, hosted in Cambodia.
Starter is enough for this API (pool of 5 connections). **Subscribing is your decision.**
Neon (option A today for the Render instance) runs in Singapore, so each query from Cambodia
crosses the network. That latency was not measured here.

### Settings per option

| | A / C (remote, TLS) | B (on the VPS) |
|---|---|---|
| `DB_URL` | `jdbc:postgresql://<DB_HOST>:5432/<DB_NAME>?sslmode=verify-full` | `jdbc:postgresql://127.0.0.1:5432/kampotourism` |
| `DB_POOL_MAX_SIZE` | 5 (stays under the Starter limit of 25) | 5 |
| `DB_POOL_MIN_IDLE` | 2 (0 only for Neon, so it can suspend) | 2 |
| Certificate check | the JVM checks against Java's trusted CAs. If the provider uses its own CA, add `&sslrootcert=/etc/kampotourism/db-ca.pem` (readable by the service) and keep `verify-full` | not needed (loopback) |

Credentials are never put in `DB_URL` (Flyway logs the URL). Use a database user that owns the
schema (Flyway needs to create and alter tables), not the provider's admin account.

### Flyway and data preservation

- Flyway runs at startup. It applies only migrations newer than the database's
  `flyway_schema_history`, validates the applied ones and **never cleans** (`clean-disabled`).
- This branch adds `V7` (destination contact details and related destinations): new nullable
  columns, one column with a default, one new table. Existing rows keep working. Earlier
  migrations are unchanged.
- Older releases ignore newer migrations (Flyway's default), so a release rollback does not
  need a database rollback.
- `install-release.sh` takes a database backup **before** every restart that could migrate,
  and stops if the backup fails.

### Moving the data (option B or C only) **[data] [server]**

Run during a short **edit freeze**: visitors only read, so it is enough that no editor saves
anything from the dump until DNS points at the new VPS.

1. Find the source PostgreSQL major version (`SELECT version();`). Install a client of **the
   same or a newer** major on the machine that runs `pg_dump`, and the same major for the new
   server (PGDG repository if Ubuntu's PostgreSQL 16 is older than the source).
2. Dump from the source, with its own credentials, read-only:
   `pg_dump --format=custom --no-owner --no-privileges -h <SRC_HOST> -U <SRC_USER> -d <SRC_DB> -f kampotourism-<date>.dump`
3. Copy the file to the VPS (`scp`), and check it: `pg_restore --list kampotourism-<date>.dump | head`.
4. Restore into the new, **empty** database (option B shown). The file is piped in because the
   `postgres` user cannot read files in your home folder:
   `sudo cat kampotourism-<date>.dump | sudo -u postgres pg_restore --no-owner --no-privileges --role=kampotourism --exit-on-error -d kampotourism`
5. Compare row counts of the main tables (`destination`, `content_item`, `media_asset`,
   `admin_user`, `flyway_schema_history`) between source and target.
6. Start the API (step 10). Flyway applies only what is missing (for example V7).

The source database is not changed by any of this. Keep it, untouched, until the new setup has
run without problems for an agreed period.

## 5. Images

The database stores only a storage key per image. URLs are built when a response is written:
Cloudinary mode gives `https://res.cloudinary.com/<cloud>/image/upload/<folder>/<key>`, local
mode gives `<PUBLIC_BASE_URL>/media/<key>`. So **existing image URLs keep working only if the
new server uses the same mode and the same location**:

- **Cloudinary on the live server**: set `MEDIA_STORAGE=cloudinary` and the *same*
  `CLOUDINARY_CLOUD_NAME` and `CLOUDINARY_FOLDER`. Nothing to copy.
- **Local disk on the live server**: set `MEDIA_STORAGE=local`, `PUBLIC_BASE_URL=https://api.tourskh.com`,
  `MEDIA_DIR=/var/lib/kampotourism/media`, and copy the live media folder there **[data]**
  (`rsync -a`, then `chown -R kampotourism:kampotourism`) during the edit freeze. Because the
  public base URL stays `https://api.tourskh.com`, the URLs do not change. Include the folder in
  backups (the backup script does this automatically in local mode).
- Switching between the modes is a separate migration (copy every file and keep the keys). It
  is not part of this move.

## 6. Configuration

Copy `.env.production.example` to `/etc/kampotourism/kampotourism.env` (mode 600, owner root).
systemd reads it as root before switching to the service user, so the app user cannot read the
file itself. Fill in every `<PLACEHOLDER>` there (with `sudoedit`, never in Git or chat). Then:

```bash
sudo /opt/kampotourism/bin/check-env.sh      # never prints values; exit 1 = fix first
```

| Variable | Value on the VPS |
|---|---|
| `SPRING_PROFILES_ACTIVE` | `prod` |
| `SERVER_ADDRESS`, `PORT` | `127.0.0.1`, `8080` (loopback only; required because the app trusts `X-Forwarded-For` from Nginx) |
| `JAVA_TOOL_OPTIONS` | heap 256–512 MB, SerialGC, exit on out-of-memory (systemd restarts it) |
| `DB_URL`, `DB_USER`, `DB_PASSWORD`, `DB_POOL_*` | section 4 |
| `SERVER_MAX_THREADS` | `40` |
| `JWT_SECRET` | new value: `openssl rand -base64 48` (changing it only signs people out) |
| `ADMIN_EMAIL`, `ADMIN_PASSWORD` | empty for an existing database (ignored once an admin exists) |
| `CORS_ALLOWED_ORIGINS` | `https://tourskh.com` (add `https://www.tourskh.com` or an admin origin only if the frontend is served from there) |
| `MEDIA_STORAGE`, `MEDIA_DIR`, `PUBLIC_BASE_URL`, `CLOUDINARY_*` | section 5 |

Never place a `.env` file in `/var/lib/kampotourism` (the service's working directory):
`application.yml` would import it. `check-env.sh` checks this.

## 7. Deployment steps

Do them in order. Steps 1–11 do not affect the live site. Step 12 (DNS) is the cutover.

**1. Order and identify the VPS [panel].** Ubuntu 24.04 LTS, size from section 3. Write down
`<VPS_IPV4>` (and `<VPS_IPV6>`). Add your SSH **public** key in the panel if it offers that.
Ask support whether VPS snapshots or backups are available.

**2. First login and an admin user [server] [confirm].** Log in as the provider instructs.
Create a sudo user with your SSH key (`adduser <ADMIN_USER>`, `usermod -aG sudo <ADMIN_USER>`,
then put your public key in `~<ADMIN_USER>/.ssh/authorized_keys`, mode 600). **Keep the first
session open** and confirm that a new session with the key and `sudo` works. Only then apply the
SSH hardening in section 10.

**3. Firewall [server] [confirm].** Allow SSH *before* enabling:
`sudo ufw allow <SSH_PORT>/tcp && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp && sudo ufw enable`.
Do not open 5432 or 8080. If DP CLOUD has a network firewall in the panel, mirror these rules.

**4. Packages and updates [server].**
`sudo apt update && sudo apt full-upgrade`, then
`sudo apt install openjdk-21-jre-headless nginx certbot curl postgresql-client unattended-upgrades`.
Set the time zone if wanted: `sudo timedatectl set-timezone Asia/Phnom_Penh`.
Add swap on a 2 GB VPS (2 GB swap file). `java -version` must show 21.

**5. Database [server] (option B) or [panel] (option C).** Option A: nothing to install.
Option B: `sudo apt install postgresql` (or the PGDG version matching the source); keep
`listen_addresses = 'localhost'` (Ubuntu's default); then
`sudo -u postgres createuser --pwprompt kampotourism` (the password is typed at the prompt, not on
the command line) and `sudo -u postgres createdb -O kampotourism kampotourism`.
Option C: create the database and an app user in the DP panel; note host, port, CA certificate.

**6. Service user and folders [server].**
`sudo adduser --system --group --no-create-home --home /var/lib/kampotourism kampotourism`,
`sudo install -d -m 755 /opt/kampotourism /opt/kampotourism/releases /opt/kampotourism/bin`,
`sudo install -d -m 700 /etc/kampotourism /var/backups/kampotourism`.
(`/var/lib/kampotourism` is created by systemd with the right owner.)

**7. Scripts and configuration [server].** Copy `deploy/dpcloud/` from this repository to the
server (for example `scp -r`), then
`sudo install -m 755 deploy/dpcloud/scripts/{lib,check-env,backup,install-release,rollback,healthcheck}.sh /opt/kampotourism/bin/`.
Create the environment file (section 6) and run `check-env.sh` until it reports OK.

**8. Production data [data]** (options B and C only): section 4, "Moving the data", and for
local images section 5. Skip for option A.

**9. systemd units [server].**
`sudo install -m 644 deploy/dpcloud/systemd/*.service deploy/dpcloud/systemd/*.timer /etc/systemd/system/`,
`sudo systemctl daemon-reload`, `sudo systemctl enable kampotourism-api` (do not start yet: there
is no JAR). `systemd-analyze verify /etc/systemd/system/kampotourism-api.service` should print nothing.

**10. First release [server].** On your workstation, in `kampotourism-api/`:
`mvn -B clean verify`, then
`deploy/dpcloud/scripts/deploy.sh --host <VPS_IPV4> --user <ADMIN_USER> --dry-run`, and the same
without `--dry-run` once the plan looks right. It identifies the server, asks you to type its
name, backs up the database, installs the JAR, starts the service and waits for
`/actuator/health` = UP (database included). On the server: `curl -s 127.0.0.1:8080/actuator/health`.

**11. Nginx without DNS [server].** Install `api.tourskh.com.http-only.conf` as described in its
header (it only answers ACME challenges), `sudo rm /etc/nginx/sites-enabled/default`,
`sudo nginx -t && sudo systemctl reload nginx`. Before any DNS change, test from your workstation:
- the API itself through an SSH tunnel: `ssh -L 18080:127.0.0.1:8080 <ADMIN_USER>@<VPS_IPV4>`, then
  open `http://localhost:18080/api/v1/destinations?size=3` and `http://localhost:18080/docs`;
- Nginx, by pinning the name to the new IP for one command:
  `curl -i --resolve api.tourskh.com:80:<VPS_IPV4> http://api.tourskh.com/.well-known/acme-challenge/test` (404 from nginx);
- with the DNS-01 certificate from step 13 (optional), the full HTTPS chain:
  `curl --resolve api.tourskh.com:443:<VPS_IPV4> https://api.tourskh.com/actuator/health`.

**12. DNS cutover [DNS] [confirm].** Only after step 11 passes and data is in place:
1. a day before, lower the TTL of the `api` A record (for example to 300 s);
2. start the edit freeze (option B/C), take the final dump, restore it (section 4), start the API;
3. change the `api.tourskh.com` A record from the current address to `<VPS_IPV4>` (and AAAA to
   `<VPS_IPV6>` only if the VPS has IPv6 and Nginx listens on it; otherwise remove or leave no AAAA);
4. leave the old server running, unchanged, until the old address no longer gets traffic.
Do not change `tourskh.com`, `www`, MX or nameserver records.

**13. HTTPS certificate [server].** With DNS pointing at the VPS:
`sudo certbot certonly --webroot -w /var/www/certbot -d api.tourskh.com`, then replace the site
file with `api.tourskh.com.conf`, `sudo nginx -t && sudo systemctl reload nginx`.
Renewal is automatic (`systemctl list-timers 'certbot*'`); add a hook once so Nginx picks up
renewed certificates:

```bash
printf '#!/bin/sh\nsystemctl reload nginx\n' | sudo tee /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
sudo chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
```

*Without a gap:* between steps 12.3 and 13 HTTPS fails on the new IP for a few minutes. To avoid
that, issue the first certificate before the cutover with a DNS-01 challenge
(`sudo certbot certonly --manual --preferred-challenges dns -d api.tourskh.com`, which asks you to
add one `_acme-challenge` TXT record **[DNS]**). Install `api.tourskh.com.conf` right away, so
HTTPS works the moment DNS switches. After the cutover run the webroot command above once with
`--force-renewal`, so that later renewals work without DNS changes.

**14. Verify and switch on routine jobs [server].** Run the checks in section 11, then
`sudo systemctl enable --now kampotourism-backup.timer kampotourism-healthcheck.timer`, and
`sudo systemctl start kampotourism-backup.service` once to see a backup succeed. Copy backups off
the server (DP-CLOUD-OPERATIONS.md). Open `https://tourskh.com` and check the pages and the admin.
End the edit freeze. After a few days without problems, turn on HSTS preloading only if you
want it (section 10), and remove `ADMIN_PASSWORD` if it was used.

**15. Rollback plan.**
- *New release misbehaves:* `sudo /opt/kampotourism/bin/rollback.sh` (previous JAR, no database change).
- *New server misbehaves after cutover:* point the A record back to the previous address
  **[DNS]**. With option A, both servers use the same database, so nothing is lost. With B/C,
  edits made on the new server after the cutover exist only in the new database; copy them back
  or repeat the edits before switching back.
- *Database problem:* restore the pre-deploy backup into a **new** database and switch `DB_URL`
  (DP-CLOUD-OPERATIONS.md, "Restore"). Never restore over the live database without a decision.

## 8. Domain readiness

| Item | Value |
|---|---|
| Name | `api.tourskh.com` |
| A record | `<VPS_IPV4>` (today: `208.122.29.148`, which may or may not be the future VPS) |
| AAAA record | `<VPS_IPV6>` only if configured end to end; otherwise none |
| TTL | 300 s around the cutover, back to the provider default afterwards |
| Nginx site | `/etc/nginx/sites-available/api.tourskh.com.conf`, `server_name api.tourskh.com` |
| Certificate | Let's Encrypt, `/etc/letsencrypt/live/api.tourskh.com/` |
| Public health URL | `https://api.tourskh.com/actuator/health` (and `/actuator/health/liveness`) |
| CORS | `CORS_ALLOWED_ORIGINS=https://tourskh.com` (the live site's origin) |
| Frontend | already calls `https://api.tourskh.com`; no frontend change is needed |

## 9. Reverse proxy requirements (Nginx file, or Caddy if kept)

- Forward to `127.0.0.1:8080`; pass `Host`, `X-Forwarded-Proto`, `X-Forwarded-Host`, `X-Forwarded-Port`.
- **Overwrite** `X-Forwarded-For` with the connecting address (Nginx: `$remote_addr`; Caddy does
  this by default). The login lockout counts failures per client IP from this header; an appended
  client-supplied value would let attackers rotate "IPs".
- Body limit at least 7 MB (the app accepts 5 MB files, 6 MB requests); the file uses 8 MB.
- Read timeout 60 s; only `/actuator/health*` exposed from Actuator.
- Spring Security already sends `X-Content-Type-Options`, `X-Frame-Options: DENY`,
  `Referrer-Policy: no-referrer`, `Permissions-Policy`, `Cache-Control` on private responses and
  `Strict-Transport-Security` on HTTPS requests; the proxy does not need to add them again.

## 10. Security checklist

| # | Item | How | Notes |
|---|---|---|---|
| 1 | SSH keys only | `PasswordAuthentication no`, `KbdInteractiveAuthentication no` in `/etc/ssh/sshd_config.d/10-hardening.conf` | **[confirm]** only after a key login + sudo is proven in a second session |
| 2 | No root login | `PermitRootLogin no` (same file), then `sudo sshd -t && sudo systemctl reload ssh` | **[confirm]** same as above |
| 3 | Firewall | `ufw`: SSH, 80, 443 only (step 3) | **[confirm]** allow SSH first |
| 4 | Database private | option B: `listen_addresses='localhost'`; option C: provider allow-list with only `<VPS_IPV4>` | port 5432 never public |
| 5 | HTTPS | Let's Encrypt, TLS 1.2/1.3, HTTP redirects to HTTPS | automatic renewal |
| 6 | HSTS | sent by the app on HTTPS (1 year, includes subdomains of `api.tourskh.com`) | no preload unless decided |
| 7 | Secrets file | `/etc/kampotourism/kampotourism.env` 600 root:root; edited with `sudoedit` | `check-env.sh` verifies |
| 8 | No secrets in logs | DB credentials outside the URL; `include-stacktrace: never`; scripts never print values | review `journalctl` output before sharing it |
| 9 | Non-root app | `User=kampotourism`, no capabilities, read-only system, private /tmp | in the unit file |
| 10 | Loopback app port | `SERVER_ADDRESS=127.0.0.1` | required for the rate limiter |
| 11 | Nginx | `server_tokens off`, login rate limit, Actuator restricted, body limit | in the site file |
| 12 | Log rotation | journald size cap; Ubuntu's Nginx logrotate (daily, 14 days) | DP-CLOUD-OPERATIONS.md |
| 13 | OS updates | `unattended-upgrades` for security updates; monthly full upgrade + reboot window | |
| 14 | Database backups | daily timer, 14 days on the VPS, copies off the VPS | DP-CLOUD-OPERATIONS.md |
| 15 | Image backups | in the same backup when `MEDIA_STORAGE=local`; Cloudinary otherwise | |
| 16 | Recovery | restore drill into a new database at least once | DP-CLOUD-OPERATIONS.md |
| 17 | Admin accounts | `ADMIN_PASSWORD` removed after the first login; strong unique passwords | lockout after 5 failures / 15 min |
| 18 | Optional | `fail2ban` for SSH, a non-default SSH port | **[confirm]** a port change needs the firewall rule first |

## 11. Checks after a deployment

```bash
BASE=https://api.tourskh.com
curl -fsS $BASE/actuator/health                    # {"status":"UP"} (includes the database)
curl -fsS $BASE/actuator/health/liveness           # {"status":"UP"}
curl -s -o /dev/null -w '%{http_code}\n' $BASE/actuator/env       # 404
curl -s -o /dev/null -w '%{http_code}\n' http://api.tourskh.com/   # 301
curl -s "$BASE/api/v1/destinations?size=1" | head -c 300          # live data, not seed data
curl -s -o /dev/null -w '%{http_code}\n' $BASE/api/v1/admin/destinations  # 401
curl -si -X OPTIONS $BASE/api/v1/destinations -H 'Origin: https://tourskh.com' \
  -H 'Access-Control-Request-Method: GET' | grep -i access-control-allow-origin
curl -sI $BASE/actuator/health | grep -i strict-transport-security
```

Then compare a few records and image URLs with what the old server returned, and sign in to the
admin once.
