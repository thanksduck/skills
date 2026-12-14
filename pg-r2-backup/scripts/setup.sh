#!/bin/bash
# Non-interactive installer for hourly Postgres -> Cloudflare R2 backups.
# Run ON the target server as root (or: ssh root@host 'bash -s -- ARGS' < setup.sh).
# Secrets via env (preferred): R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY
set -euo pipefail

DB_NAME=""; BUCKET=""; R2_ACCOUNT_ID=""; ENDPOINT=""; REMOTE_NAME="r2"; REMOTE_PREFIX=""
CRON="0 * * * *"; RETENTION_HOURS=48; BACKUP_ROOT="/root/backup"; SCRIPT_PATH=""; LOG="/root/pg_backup.log"
DUMP_MODE="su"; PG_SU_USER="postgres"; DATABASE_URL=""; DOCKER_CONTAINER=""; DOCKER_PG_USER="postgres"
RCLONE_CONF="${RCLONE_CONFIG:-/root/.config/rclone/rclone.conf}"; NO_CRON=0; FORCE_REMOTE=0; MIN_BYTES=1000

while [ $# -gt 0 ]; do case "$1" in
  --db) DB_NAME=$2; shift 2;;            --bucket) BUCKET=$2; shift 2;;
  --account-id) R2_ACCOUNT_ID=$2; shift 2;; --endpoint) ENDPOINT=$2; shift 2;;
  --remote-name) REMOTE_NAME=$2; shift 2;;  --prefix) REMOTE_PREFIX=$2; shift 2;;
  --cron) CRON=$2; shift 2;;             --retention-hours) RETENTION_HOURS=$2; shift 2;;
  --backup-root) BACKUP_ROOT=$2; shift 2;; --script-path) SCRIPT_PATH=$2; shift 2;;
  --log) LOG=$2; shift 2;;               --dump-mode) DUMP_MODE=$2; shift 2;;
  --pg-su-user) PG_SU_USER=$2; shift 2;;  --database-url) DATABASE_URL=$2; shift 2;;
  --docker-container) DOCKER_CONTAINER=$2; shift 2;; --docker-pg-user) DOCKER_PG_USER=$2; shift 2;;
  --rclone-conf) RCLONE_CONF=$2; shift 2;; --no-cron) NO_CRON=1; shift;;
  --force-remote) FORCE_REMOTE=1; shift;; --min-bytes) MIN_BYTES=$2; shift 2;;
  *) echo "unknown arg $1"; exit 2;; esac; done

[ -n "$DB_NAME" ] && [ -n "$BUCKET" ] || { echo "need --db and --bucket"; exit 2; }
PREFIX="${REMOTE_PREFIX:-$DB_NAME}"
SCRIPT_PATH="${SCRIPT_PATH:-/root/pg_hourly_backup_${DB_NAME}.sh}"
CONF_PATH="${SCRIPT_PATH%.sh}.conf"
[ -n "$ENDPOINT" ] || { [ -n "$R2_ACCOUNT_ID" ] && ENDPOINT="https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com"; }

# 1. rclone
if ! command -v rclone >/dev/null; then
  echo ">> installing rclone"; curl -fsSL https://rclone.org/install.sh | bash
fi
# 2. rclone remote
mkdir -p "$(dirname "$RCLONE_CONF")"; touch "$RCLONE_CONF"; chmod 600 "$RCLONE_CONF"
export RCLONE_CONFIG="$RCLONE_CONF"
if rclone listremotes | grep -qx "${REMOTE_NAME}:" && [ $FORCE_REMOTE -eq 0 ]; then
  echo ">> rclone remote '${REMOTE_NAME}' already exists, reusing (use --force-remote to overwrite)"
else
  : "${R2_ACCESS_KEY_ID:?set R2_ACCESS_KEY_ID}" "${R2_SECRET_ACCESS_KEY:?set R2_SECRET_ACCESS_KEY}" "${ENDPOINT:?need --account-id or --endpoint}"
  rclone config delete "$REMOTE_NAME" 2>/dev/null || true
  rclone config create "$REMOTE_NAME" s3 provider Cloudflare \
    access_key_id "$R2_ACCESS_KEY_ID" secret_access_key "$R2_SECRET_ACCESS_KEY" \
    endpoint "$ENDPOINT" acl private no_check_bucket true >/dev/null
  echo ">> rclone remote '${REMOTE_NAME}' written to $RCLONE_CONF"
fi
rclone lsd "${REMOTE_NAME}:${BUCKET}" >/dev/null 2>&1 || rclone lsf "${REMOTE_NAME}:${BUCKET}" --max-depth 1 >/dev/null \
  || { echo "!! cannot access ${REMOTE_NAME}:${BUCKET} (check token, bucket, IP scope)"; exit 1; }
echo ">> R2 access OK"

# 3. pg tooling check
command -v pg_dump >/dev/null || [ "$DUMP_MODE" = docker ] || { echo "!! pg_dump missing (apt install postgresql-client)"; exit 1; }

# 4. config + script
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TPL="$HERE/pg_backup.sh.tpl"
[ -f "$TPL" ] || { echo "!! template not found next to setup.sh; copy scripts/ dir to the server and run from there"; exit 1; }
umask 077
cat > "$CONF_PATH" <<CONF
DB_NAME="$DB_NAME"
DUMP_MODE="$DUMP_MODE"
PG_SU_USER="$PG_SU_USER"
DATABASE_URL="$DATABASE_URL"
DOCKER_CONTAINER="$DOCKER_CONTAINER"
DOCKER_PG_USER="$DOCKER_PG_USER"
BACKUP_ROOT="$BACKUP_ROOT"
RCLONE_REMOTE="${REMOTE_NAME}:${BUCKET}/${PREFIX}"
RETENTION_HOURS=$RETENTION_HOURS
FILE_PREFIX="$DB_NAME"
MIN_BYTES=$MIN_BYTES
export RCLONE_CONFIG="$RCLONE_CONF"
CONF
sed "s#__CONF__#$CONF_PATH#g" "$TPL" > "$SCRIPT_PATH"; chmod 700 "$SCRIPT_PATH"
echo ">> wrote $SCRIPT_PATH and $CONF_PATH"

# 5. cron
if [ $NO_CRON -eq 0 ]; then
  LINE="$CRON $SCRIPT_PATH >> $LOG 2>&1"
  # `|| true`: with no crontab yet (or only our line) grep -v selects nothing and exits 1, which
  # set -e/pipefail would turn into an abort before the line is added.
  { crontab -l 2>/dev/null | grep -vF "$SCRIPT_PATH" || true; echo "$LINE"; } | crontab -
  echo ">> cron installed: $LINE"
fi

# 6. test run
echo ">> test run"; "$SCRIPT_PATH"
echo ">> remote listing:"; rclone lsf -R "${REMOTE_NAME}:${BUCKET}/${PREFIX}" | tail -5
