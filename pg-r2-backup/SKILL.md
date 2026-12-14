---
name: pg-r2-backup
description: Set up scheduled PostgreSQL backups to Cloudflare R2 on any server (local or via ssh). Installs rclone, writes the R2 rclone config, generates a backup script with rolling retention, installs the cron job and runs a test. Use when asked to add/setup DB backups, pg_hourly_backup, pg_dump to R2/rclone, or to replicate the backup setup from another server.
---

# pg-r2-backup

Sets up `pg_dump | gzip` -> local dir -> Cloudflare R2 (via rclone) on a cron schedule, with rolling retention
(local + remote). All the work is done by `scripts/setup.sh` (non-interactive, flag/env driven), so any agent
or a human can run it. Your job is to collect the inputs, run it, and verify.

## Step 1: Ask the user (use AskUserQuestion; skip anything already known)

1. **Target server**: this machine, or `ssh user@host`? (If ssh, confirm it works non-interactively.)
2. **Database name** (offer to list: `su postgres -c "psql -lqt"`), and **dump mode**:
   - `su` (default): local Postgres, `su postgres -c pg_dump` (peer auth)
   - `url`: `--database-url postgres://user:pass@host/db`
   - `docker`: `--docker-container NAME [--docker-pg-user USER]`
3. **Schedule**: every hour (default `0 * * * *`), every 30 min / 15 min / 6h / 12h / daily, or custom cron.
4. **Retention**: how long to keep backups (default 48 hours; accept "2 days", "7 days" -> `--retention-hours`).
   Rolling window, applied to both local and R2.
5. **R2 target**: bucket name, remote path prefix (default = db name, giving `r2:BUCKET/PREFIX/YYYY/MM/DD/`),
   rclone remote name (default `r2`), local backup dir (default `/root/backup`).
6. **rclone config**: first check if the remote already exists on the target
   (`rclone listremotes`, config path via `rclone config file`). If the wanted remote exists, reuse it and
   do not ask for credentials. Otherwise ask for the config path (default `/root/.config/rclone/rclone.conf`)
   and the credentials below.

## Step 2: Credentials (only if the rclone remote doesn't exist yet)

Ask the user to create a **Cloudflare R2 API token** (R2 > Manage API tokens > Create) with:
- Permission: **Object Read & Write**, scoped to **only the one bucket** used for backups
- **Client IP address filtering: add the server's public IP** (`curl -4 ifconfig.me` on the server).
  Tell the user plainly: *IP-scoping the token means it only works from this server, so even if it leaks it is
  useless elsewhere, which makes it safe to paste here.*
- TTL: none (or long)

Request these values: **Account ID**, **Access Key ID**, **Secret Access Key** (S3 credentials shown once on
token creation; NOT the Cloudflare API bearer token). Optionally a custom `--endpoint` for EU/jurisdiction buckets
(`https://<account>.eu.r2.cloudflarestorage.com`).

Never write the secret to files in the repo, never echo it back, don't put it on a command line (shows in `ps`);
pass via env vars. Don't save it to memory.

## Step 3: Run

Copy `scripts/` (setup.sh + pg_backup.sh.tpl) to the target and run there as root:

```bash
scp -r ~/.claude/skills/pg-r2-backup/scripts root@HOST:/root/pgbk_setup
ssh root@HOST 'R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=... bash /root/pgbk_setup/setup.sh \
  --db myapp --bucket database --account-id <ACCOUNT_ID> \
  --cron "0 * * * *" --retention-hours 48 --backup-root /root/backup'
ssh root@HOST 'rm -rf /root/pgbk_setup'   # templates only needed during setup
```

Flags: `--db --bucket --account-id|--endpoint --remote-name r2 --prefix <db> --cron --retention-hours
--backup-root --script-path --log --dump-mode su|url|docker --pg-su-user --database-url --docker-container
--docker-pg-user --rclone-conf --no-cron --force-remote --min-bytes`. Run with no args-error to see requirements.

What it does (idempotent, safe to re-run; replaces its own cron line):
1. installs rclone if missing (`curl https://rclone.org/install.sh | bash`)
2. writes the R2 remote into the rclone config (chmod 600), verifies bucket access
3. writes `/root/pg_hourly_backup_<db>.sh` + `.conf` (all settings live in the `.conf`; edit there)
4. adds the cron entry (log: `/root/pg_backup.log`)
5. runs one backup and lists the R2 result

## Step 4: Verify and report

- Confirm the test dump uploaded (`rclone lsf -R REMOTE:BUCKET/PREFIX`), `crontab -l` shows the entry,
  and `zcat <file> | grep -c "^CREATE TABLE"` is sane.
- Tell the user: script path, conf path, cron line, retention, R2 path, and how to restore:
  `rclone copy r2:BUCKET/PREFIX/YYYY/MM/DD/FILE /tmp/ && gunzip -c FILE | psql -d NEWDB`
- Optional: suggest a monthly restore test, and a separate long-term (daily) prefix if >retention history matters.

## Notes
- Multiple DBs on one server: re-run with a different `--db` **and its own `--backup-root`** (e.g.
  `/root/backup/<db>`): local retention runs `find` over the whole backup root, so DBs must not share one.
  Different script/conf/cron line; reuses the remote.
- The bucket must exist before setup (it checks access). The remote is written with `no_check_bucket true`, so a
  plain `rclone mkdir r2:BUCKET` silently does nothing: create it with
  `rclone mkdir --s3-no-check-bucket=false r2:BUCKET` (needs a token allowed to create buckets) or in the dashboard.
- Monitoring: after each verified upload the script writes `$BACKUP_ROOT/.last-upload` (`<epoch> <bytes> <file>`).
  Alert when it is older than the schedule allows (e.g. a monitoring bot that checks every project with a db).
- Dump is aborted and not uploaded if smaller than `--min-bytes` (default 1000) or fails `gzip -t`.
- `set -o pipefail` ensures a failed pg_dump fails the run (never uploads a truncated dump).
- Reference implementation: `root@n4e:/root/pg_hourly_backup.sh` (original, calendar-day retention).
