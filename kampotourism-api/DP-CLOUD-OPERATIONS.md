# Running Kampotourism API on the DP CLOUD VPS

Daily operations for the setup described in [DP-CLOUD-DEPLOYMENT.md](DP-CLOUD-DEPLOYMENT.md).
All commands run **on the server** with `sudo` unless they say otherwise. Paths are the ones
that guide creates.

## Everyday commands

| Task | Command |
|---|---|
| Status | `systemctl status kampotourism-api` |
| Follow the app log | `journalctl -u kampotourism-api -f` |
| Log of the last start | `journalctl -u kampotourism-api -b -n 200 --no-pager` |
| Errors only, today | `journalctl -u kampotourism-api -p warning --since today` |
| Health (incl. database) | `curl -s 127.0.0.1:8080/actuator/health` |
| Restart (about 30 s of 502s) | `sudo systemctl restart kampotourism-api` |
| Active release | `readlink -f /opt/kampotourism/current.jar` |
| Releases and history | `sudo /opt/kampotourism/bin/rollback.sh --list`, `cat /opt/kampotourism/releases.log` |
| Check configuration | `sudo /opt/kampotourism/bin/check-env.sh` |
| Edit configuration | `sudoedit /etc/kampotourism/kampotourism.env`, then check-env, then restart |
| Nginx logs | `/var/log/nginx/api.tourskh.com.access.log`, `.error.log` |
| Nginx config test / reload | `sudo nginx -t && sudo systemctl reload nginx` |
| Timers | `systemctl list-timers 'kampotourism-*' 'certbot*'` |
| Anything failed? | `systemctl --failed` |

Before sharing log output, read it: the app does not log secrets, but request URLs and email
addresses of admins who sign in can appear.

## Deploy a new version

On your workstation, in `kampotourism-api/` (tests need Docker):

```bash
mvn -B clean verify
deploy/dpcloud/scripts/deploy.sh --host <VPS_IPV4> --user <ADMIN_USER> --dry-run
deploy/dpcloud/scripts/deploy.sh --host <VPS_IPV4> --user <ADMIN_USER>
```

The script shows the server it reached and asks you to type its name. On the server,
`install-release.sh` checks the configuration, backs up the database (and stops if that
fails), switches `current.jar`, restarts the service and waits up to 3 minutes for
`/actuator/health` to report UP. New Flyway migrations run during that start. It keeps the 5
newest release JARs.

If something fails, it prints the last 60 log lines and leaves the new release in place so you
can read the error. To go back, run the rollback below.

## Roll back a release

```bash
sudo /opt/kampotourism/bin/rollback.sh --dry-run       # shows current and previous
sudo /opt/kampotourism/bin/rollback.sh                 # previous release, asks to type 'rollback'
sudo /opt/kampotourism/bin/rollback.sh --to kampotourism-api-<release>.jar
```

The database is not touched. Flyway migrations are additive and older releases ignore newer
migrations, so the previous release normally starts on the newer schema. If its log shows a
Flyway or schema error, that release cannot run on the current schema: either fix forward, or
restore the pre-deploy backup as described under "Restore" (a separate decision).

## Backups

What is backed up, by `/opt/kampotourism/bin/backup.sh`:

| What | Where | When |
|---|---|---|
| Database (`pg_dump` custom format, checked with `pg_restore --list`, plus `.sha256`) | `/var/backups/kampotourism/db/` | daily 03:30 (timer) and before every deploy |
| Images, only with `MEDIA_STORAGE=local` (tar.gz of `MEDIA_DIR`) | `/var/backups/kampotourism/media/` | same |
| Images with Cloudinary | in Cloudinary (not on this server) | n/a |
| Configuration `/etc/kampotourism/kampotourism.env` | **not** backed up automatically (it holds secrets) | keep the values in a password manager |

Retention: 14 days on the server (`--keep-days`). The backup folder is mode 700, root only.

```bash
sudo systemctl start kampotourism-backup.service        # backup now
journalctl -u kampotourism-backup -n 30 --no-pager      # result
ls -lh /var/backups/kampotourism/db | tail
sudo /opt/kampotourism/bin/backup.sh --dry-run          # what would be backed up
```

`pg_dump` must be the same or a newer major version than the database server. After a
PostgreSQL upgrade, upgrade `postgresql-client` too; the backup fails loudly otherwise.

**Copies off the server.** A backup that only exists on the VPS is lost with the VPS. At least
weekly, copy the newest files to a place that is not this VPS. From your workstation (the files
are root-only, so copy them through `sudo`):

```bash
ssh <ADMIN_USER>@<VPS_IPV4> 'sudo tar -C /var/backups/kampotourism -cf - db media' > kampotourism-backups-$(date +%F).tar
```

Store that file encrypted (it contains all content and admin password hashes). With DP Managed
Database (option C), the provider's daily backups and point-in-time recovery come on top.
DP CLOUD's own VPS backup and S3 Vault products would be paid options to ask support about.

## Restore

**[data] Decide before you do this**, and take a fresh backup of the current state first (the
restore target is a new database, so the current one stays as it is).

1. Pick the dump and verify it:
   `cd /var/backups/kampotourism/db && sha256sum -c kampotourism-<time>-<label>.dump.sha256`
2. Restore into a **new** database (option B shown; for a remote database use `-h`/`-U` and the
   provider's admin account):

   ```bash
   sudo -u postgres createdb -O kampotourism kampotourism_restore
   # piped, because the backup files are readable by root only
   sudo cat /var/backups/kampotourism/db/kampotourism-<time>-<label>.dump |
     sudo -u postgres pg_restore --no-owner --no-privileges --role=kampotourism \
     --exit-on-error -d kampotourism_restore
   ```

3. Check it: row counts of `destination`, `content_item`, `media_asset`, `admin_user`, and
   `SELECT version, success FROM flyway_schema_history ORDER BY installed_rank DESC LIMIT 3;`
4. Switch: in `/etc/kampotourism/kampotourism.env` change only the database name in `DB_URL` to
   `kampotourism_restore`, roll back the JAR if the backup predates its migrations, then
   `sudo systemctl restart kampotourism-api` and check health.
5. Keep the previous database until you are sure; drop it later only as a deliberate step.

Local images: `sudo tar -C /var/lib/kampotourism -xzf /var/backups/kampotourism/media/media-<time>-<label>.tar.gz`
restores the `media/` folder (extract into an empty folder first if you only need some files),
then `sudo chown -R kampotourism:kampotourism /var/lib/kampotourism/media`.

**Practise once** after go-live: restore last night's dump into `kampotourism_restore`, count the
rows, drop the test database. A restore that was never tried is not a plan.

## Losing the whole VPS

1. New VPS: DP-CLOUD-DEPLOYMENT.md steps 1–7 and 9.
2. Database: option A/C, nothing to do; option B, restore the newest off-server dump (step 8
   procedure). Edits made after that dump are lost; that is the recovery point.
3. Images: Cloudinary, nothing to do; local mode, extract the newest media archive.
4. Re-create the environment file from your password manager; `check-env.sh`.
5. Deploy the JAR (the commit that was running), point DNS to the new IP, issue the certificate.

## Monitoring (no paid tools)

| What | How |
|---|---|
| App down or unhealthy, Nginx down | `kampotourism-healthcheck.timer` every 5 minutes; problems in `journalctl -t kampotourism-healthcheck` and `systemctl --failed` |
| Database unreachable | the same check: `/actuator/health` includes the database |
| Crashes, out of memory | `Restart=on-failure` restarts the JVM (`-XX:+ExitOnOutOfMemoryError`); see `journalctl -u kampotourism-api -g OutOfMemoryError`; restart loops stop after 5 tries in 5 minutes (`systemctl status` shows it) |
| Disk over 85 %, memory under 10 % available | healthcheck |
| Backup older than 26 hours | healthcheck |
| Certificate expiring within 14 days | healthcheck |
| CPU and memory now | `top`, `free -h`, `systemd-cgtop`, `systemctl status kampotourism-api` (shows memory) |
| From outside | optional: a free external uptime monitor on `https://api.tourskh.com/actuator/health` (for example UptimeRobot's free plan) for alerts by email; sign-up is your choice |

The healthcheck only reports. Nothing sends alerts by itself; look at `systemctl --failed`
regularly, or add the external monitor for notifications.

**Log retention.** journald keeps logs in `/var/log/journal`. Cap it once:

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=500M\nMaxRetentionSec=30day\n' | sudo tee /etc/systemd/journald.conf.d/kampotourism.conf
sudo systemctl restart systemd-journald
```

Nginx logs are rotated by Ubuntu's `/etc/logrotate.d/nginx` (daily, 14 files, compressed).
Nothing else writes log files.

## Updates

- **Security updates**: `unattended-upgrades` (installed in step 4) applies Ubuntu security
  updates daily. Check `/var/log/unattended-upgrades/`.
- **Monthly**: `sudo apt update && sudo apt full-upgrade`, then reboot in a quiet hour if
  `/var/run/reboot-required` exists. The API starts by itself after boot (unit is enabled).
- **Java**: Ubuntu's `openjdk-21-jre-headless` updates with the OS. Restart the API afterwards
  (`systemctl restart kampotourism-api`) so it runs on the patched JVM.
- **PostgreSQL (option B)**: minor updates come with the OS. A major upgrade is a separate,
  planned task (`pg_upgradecluster`) after a backup.

## Rotating secrets

Edit with `sudoedit /etc/kampotourism/kampotourism.env`, run `check-env.sh`, restart. Never put a
secret on a command line: `sudo` logs every command it runs, and shells keep a history.

| Secret | Effect of changing it |
|---|---|
| `JWT_SECRET` | everyone signed in must sign in again; nothing else |
| `DB_PASSWORD` | change it in PostgreSQL first (`sudo -u postgres psql`, then `\password kampotourism`, which prompts and keeps it out of logs and history; or in the provider panel), then in the file, then restart |
| `CLOUDINARY_API_SECRET` | regenerate in Cloudinary, update, restart; image URLs do not change |
| Admin passwords | through the admin; the lockout is 5 failures per IP and email for 15 minutes |

## Known limits

- One instance: the login lockout lives in memory and resets on restart (revoked tokens are
  stored in the database and survive restarts).
- A restart means roughly 20–60 seconds of 502 responses (one JVM, no second instance).
- Local image storage ties images to this VPS's disk; back it up, or use Cloudinary.
