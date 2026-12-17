#!/bin/bash
set -e

# Export MySQL variables so cron jobs can access them
printenv | grep -E "^MYSQL_" | sed 's/^/export /' > /etc/backup.env
chmod 600 /etc/backup.env

# Default schedule: daily at 02:00 AM (override via BACKUP_SCHEDULE env var)
SCHEDULE="${BACKUP_SCHEDULE:-0 2 * * *}"

echo "${SCHEDULE} root /usr/local/bin/backup.sh >> /proc/1/fd/1 2>&1" > /etc/cron.d/mysql-backup
chmod 0644 /etc/cron.d/mysql-backup

echo "[Backup] Cron scheduled with: ${SCHEDULE}"
exec crond -n
