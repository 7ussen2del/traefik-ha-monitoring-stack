#!/bin/bash
set -u

PRIMARY_HOST="db-primary"
REPLICA_HOST="db-replica"
DYNAMIC_FILE="/traefik/dynamic.yml"
MAX_FAILS=3
INTERVAL=5
FAIL_COUNT=0

# Guard against repeating failover if the container restarts after promotion
if grep -q "name: mysql-replica, weight: 1" "$DYNAMIC_FILE" 2>/dev/null; then
  echo "[Watchdog] Failover already active on $REPLICA_HOST. Standing by..."
  while true; do sleep 3600; done
fi

echo "[Watchdog] Monitoring $PRIMARY_HOST every ${INTERVAL}s..."

while true; do
  if mysqladmin ping -h "$PRIMARY_HOST" -uroot -p"$MYSQL_ROOT_PASSWORD" --connect-timeout=3 --silent >/dev/null 2>&1; then
    FAIL_COUNT=0
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    echo "[Watchdog] $PRIMARY_HOST ping failed ($FAIL_COUNT/$MAX_FAILS)"
  fi

  if [ "$FAIL_COUNT" -ge "$MAX_FAILS" ]; then
    echo "[Watchdog] Primary is DOWN! Promoting $REPLICA_HOST..."

     # 1. Fencing: try to lock old primary in case it's only a brief network blip
    mysql -h "$PRIMARY_HOST" -uroot -p"$MYSQL_ROOT_PASSWORD" --connect-timeout=2 \
      -e "SET GLOBAL super_read_only = ON;" >/dev/null 2>&1 || true

    # 2. Promote replica in memory only (keeps PERSIST_ONLY protection on restart)
    mysql -h "$REPLICA_HOST" -uroot -p"$MYSQL_ROOT_PASSWORD" \
      -e "STOP REPLICA; RESET REPLICA ALL; SET GLOBAL super_read_only = OFF; SET GLOBAL read_only = OFF;"

    # 2. Update Traefik dynamic.yml to route 100% of traffic to the replica
    cat <<'YAML' > "$DYNAMIC_FILE"
tcp:
  routers:
    mysql-router:
      entryPoints: ["mysql"]
      rule: "HostSNI(`*`)"
      service: mysql-weighted

  services:
    mysql-weighted:
      weighted:
        services: [{name: mysql-primary, weight: 0}, {name: mysql-replica, weight: 1}]

    mysql-primary:
      loadBalancer:
        servers: [{address: "db-primary:3306"}]

    mysql-replica:
      loadBalancer:
        servers: [{address: "db-replica:3306"}]
YAML

    echo "[Watchdog] Failover completed. Traffic routed to $REPLICA_HOST (One-way failover active)."
    # Pause monitoring to prevent split-brain until manual resync is performed
    while true; do sleep 3600; done
  fi

  sleep "$INTERVAL"
done
