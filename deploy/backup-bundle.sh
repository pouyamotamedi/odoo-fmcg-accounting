#!/bin/bash
# FMCG nightly backup bundle — identical structure to the manual UI backup:
# tar.gz containing dump.sql (pg_dump --no-owner) + filestore/ directory.
# Usage: backup-bundle.sh [db_name]   (default: shop3)
# Uploads via rclone remote "gdrive" to folder "habel-backups" if configured.
set -euo pipefail

DB_NAME="${1:-shop3}"
BACKUP_DIR="/opt/fmcg-backups/${DB_NAME}-bundle"
LOG_FILE="/var/log/fmcg-backup-bundle.log"
LOCK_FILE="/run/fmcg-backup-bundle-${DB_NAME}.lock"
KEEP_LOCAL=7
DATE="$(date +%Y-%m-%d)"
ARCHIVE_NAME="backup_${DB_NAME}_${DATE}.tar.gz"
FILESTORE_SRC="/home/odoo/.local/share/Odoo/filestore/${DB_NAME}"
RCLONE_REMOTE="gdrive:habel-backups"

mkdir -p "${BACKUP_DIR}"
exec >>"${LOG_FILE}" 2>&1
echo "[$(date '+%F %T %Z')] backup start db=${DB_NAME}"

exec 9>"${LOCK_FILE}"
if ! flock -n 9; then
  echo "[$(date '+%F %T %Z')] another backup is running, exiting"
  exit 0
fi

# DB password: read from odoo.conf of the matching instance if present
# (never printed). Falls back to peer/trust auth as user odoo.
PGPASSWORD_VALUE=""
for conf in "/opt/fmcg-${DB_NAME}/odoo.conf" "/etc/odoo-${DB_NAME}.conf" "/etc/odoo.conf"; do
  if [ -f "${conf}" ]; then
    PGPASSWORD_VALUE="$(grep -E '^db_password' "${conf}" | head -1 | cut -d= -f2- | tr -d ' \r' || true)"
    [ -n "${PGPASSWORD_VALUE}" ] && break
  fi
done

TMP_DIR="$(mktemp -d /tmp/fmcg-backup-XXXXXX)"
trap 'rm -rf "${TMP_DIR}"' EXIT
mkdir -p "${TMP_DIR}/bundle"

if [ -n "${PGPASSWORD_VALUE}" ]; then
  PGPASSWORD="${PGPASSWORD_VALUE}" pg_dump -h localhost -U odoo --no-owner \
    --file "${TMP_DIR}/bundle/dump.sql" "${DB_NAME}"
else
  sudo -u odoo pg_dump -h localhost -U odoo --no-owner \
    --file "${TMP_DIR}/bundle/dump.sql" "${DB_NAME}"
fi

TAR_ARGS=(-czf "${BACKUP_DIR}/${ARCHIVE_NAME}.tmp" -C "${TMP_DIR}/bundle" dump.sql)
if [ -d "${FILESTORE_SRC}" ]; then
  TAR_ARGS+=(--transform="s,^${DB_NAME},filestore," -C "$(dirname "${FILESTORE_SRC}")" "${DB_NAME}")
fi
tar "${TAR_ARGS[@]}"
mv "${BACKUP_DIR}/${ARCHIVE_NAME}.tmp" "${BACKUP_DIR}/${ARCHIVE_NAME}"
chmod 600 "${BACKUP_DIR}/${ARCHIVE_NAME}"
SIZE="$(du -h "${BACKUP_DIR}/${ARCHIVE_NAME}" | cut -f1)"
echo "[$(date '+%F %T %Z')] bundle created: ${ARCHIVE_NAME} (${SIZE})"

# Keep only the newest KEEP_LOCAL local bundles
ls -1t "${BACKUP_DIR}"/backup_"${DB_NAME}"_*.tar.gz 2>/dev/null | tail -n +$((KEEP_LOCAL + 1)) | xargs -r rm -f

# Upload to Google Drive if rclone remote is configured
if command -v rclone >/dev/null 2>&1 && rclone listremotes 2>/dev/null | grep -qx 'gdrive:'; then
  rclone copyto "${BACKUP_DIR}/${ARCHIVE_NAME}" "${RCLONE_REMOTE}/${ARCHIVE_NAME}" \
    --checksum --retries 3
  echo "[$(date '+%F %T %Z')] uploaded to ${RCLONE_REMOTE}/${ARCHIVE_NAME}"
else
  echo "[$(date '+%F %T %Z')] rclone remote gdrive not configured; local backup only"
fi

echo "[$(date '+%F %T %Z')] backup done db=${DB_NAME}"
