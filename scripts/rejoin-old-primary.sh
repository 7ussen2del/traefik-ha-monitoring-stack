#!/usr/bin/env bash
set -euo pipefail

OLD_PRIMARY="${1:-db-primary}"
NEW_PRIMARY="${2:-db-replica}"
REPL_USER="repl"
REPL_PASS="repl_password"

echo "[Rejoin] Checking connectivity..."
docker compose exec -T "$OLD_PRIMARY" sh -c 'mysqladmin ping -uroot -p"$MYSQL_ROOT_PASSWORD" --silent' >/dev/null
docker compose exec -T "$NEW_PRIMARY" sh -c 'mysqladmin ping -uroot -p"$MYSQL_ROOT_PASSWORD" --silent' >/dev/null

echo "[Rejoin] Locking $OLD_PRIMARY as super_read_only..."
docker compose exec -T "$OLD_PRIMARY" sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SET GLOBAL super_read_only = ON;"' 2>/dev/null

OLD_GTID=$(docker compose exec -T "$OLD_PRIMARY" sh -c \
  'mysql -N -s -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SELECT REPLACE(@@GLOBAL.gtid_executed, \"\n\", \"\");"' 2>/dev/null | tr -d '\r\n')
NEW_GTID=$(docker compose exec -T "$NEW_PRIMARY" sh -c \
  'mysql -N -s -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SELECT REPLACE(@@GLOBAL.gtid_executed, \"\n\", \"\");"' 2>/dev/null | tr -d '\r\n')

echo "Old Primary ($OLD_PRIMARY) GTID: $OLD_GTID"
echo "New Primary ($NEW_PRIMARY) GTID: $NEW_GTID"

ERRANT=$(docker compose exec -T "$NEW_PRIMARY" sh -c \
  "mysql -N -s -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -e \"SELECT GTID_SUBTRACT('$OLD_GTID', '$NEW_GTID');\"" 2>/dev/null | tr -d '\r\n')

if [ -n "$ERRANT" ]; then
  echo "[ABORT] Errant transactions detected on $OLD_PRIMARY: $ERRANT"
  echo "Do NOT attach directly. Rebuild $OLD_PRIMARY from a fresh mysqldump of $NEW_PRIMARY."
  exit 1
fi

echo "[Rejoin] No errant GTIDs found. Ensuring replication user exists on $NEW_PRIMARY..."
docker compose exec -T "$NEW_PRIMARY" sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -e \"
  CREATE USER IF NOT EXISTS '$REPL_USER'@'%' IDENTIFIED WITH mysql_native_password BY '$REPL_PASS';
  GRANT REPLICATION SLAVE ON *.* TO '$REPL_USER'@'%';
  FLUSH PRIVILEGES;
\"" 2>/dev/null

echo "[Rejoin] Attaching $OLD_PRIMARY as a replica of $NEW_PRIMARY..."
docker compose exec -T "$OLD_PRIMARY" sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -e \"
  STOP REPLICA;
  RESET REPLICA ALL;
  CHANGE REPLICATION SOURCE TO
    SOURCE_HOST='$NEW_PRIMARY',
    SOURCE_USER='$REPL_USER',
    SOURCE_PASSWORD='$REPL_PASS',
    SOURCE_AUTO_POSITION=1;
  START REPLICA;
\"" 2>/dev/null

sleep 2
echo "[Rejoin] Replication status on $OLD_PRIMARY:"
docker compose exec -T "$OLD_PRIMARY" sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SHOW REPLICA STATUS\G"' 2>/dev/null \
  | grep -E "Source_Host|Replica_IO_Running|Replica_SQL_Running|Last_.*Error"
