#!/usr/bin/env bash
set -euo pipefail

REPL_USER="repl"
REPL_PASS="repl_password"

echo "[Init] Unlocking db-primary in memory (keeps PERSIST_ONLY protection on restart)..."
docker compose exec -T db-primary sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "
  SET GLOBAL super_read_only = OFF;
  SET GLOBAL read_only = OFF;
"' 2>/dev/null

echo "[Init] Resetting db-replica and applying PERSIST_ONLY super_read_only..."
docker compose exec -T db-replica sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "
  SET PERSIST_ONLY super_read_only = ON;
  STOP REPLICA;
  RESET REPLICA ALL;
  RESET MASTER;
  SET GLOBAL super_read_only = OFF;
  SET GLOBAL read_only = OFF;
"' 2>/dev/null

echo "[Init] Syncing todo_app snapshot with GTIDs from db-primary to db-replica..."
docker compose exec -T db-primary sh -c \
  'mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction --set-gtid-purged=ON --databases todo_app' 2>/dev/null \
  | docker compose exec -T db-replica sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD"' 2>/dev/null

echo "[Init] Locking db-replica and starting GTID replication..."
docker compose exec -T db-replica sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -e \"
  SET GLOBAL super_read_only = ON;
  CHANGE REPLICATION SOURCE TO
    SOURCE_HOST='db-primary',
    SOURCE_USER='$REPL_USER',
    SOURCE_PASSWORD='$REPL_PASS',
    SOURCE_AUTO_POSITION=1;
  START REPLICA;
\"" 2>/dev/null

sleep 2
docker compose exec -T db-replica sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SHOW REPLICA STATUS\G"' 2>/dev/null \
  | grep -E "Source_Host|Replica_IO_Running|Replica_SQL_Running|Last_.*Error"
