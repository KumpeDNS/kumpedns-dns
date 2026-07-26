#!/bin/bash
# KumpeDNS MariaDB entrypoint: role-aware conf + replica bootstrap from env.
set -euo pipefail

MODE="${MARIADB_REPLICATION_MODE:-master}"
SERVER_ID="${MARIADB_SERVER_ID:-1}"
REPL_USER="${MARIADB_REPLICATION_USER:-repl}"
REPL_PASSWORD="${MARIADB_REPLICATION_PASSWORD:-repl-secret}"
MASTER_HOST="${MARIADB_MASTER_HOST:-}"
MASTER_PORT="${MARIADB_MASTER_PORT:-3306}"
ROOT_PASSWORD="${MARIADB_ROOT_PASSWORD:-${MYSQL_ROOT_PASSWORD:-}}"
MASTER_ROOT_PASSWORD="${MARIADB_MASTER_ROOT_PASSWORD:-${ROOT_PASSWORD}}"

write_slave_cnf() {
  cat > /etc/mysql/conf.d/51-replication-slave.cnf <<EOF
[mysqld]
server-id=${SERVER_ID}
relay-log=relay-bin
read_only=1
EOF
}

wait_for_master() {
  echo "Waiting for primary MariaDB at ${MASTER_HOST}:${MASTER_PORT}..."
  for _ in $(seq 1 90); do
    if mariadb-admin ping -h"${MASTER_HOST}" -P"${MASTER_PORT}" -uroot -p"${MASTER_ROOT_PASSWORD}" --silent; then
      return 0
    fi
    sleep 2
  done
  echo "Primary MariaDB not reachable at ${MASTER_HOST}:${MASTER_PORT}" >&2
  return 1
}

ensure_repl_user_on_primary() {
  mariadb -h"${MASTER_HOST}" -P"${MASTER_PORT}" -uroot -p"${MASTER_ROOT_PASSWORD}" -e "
    CREATE USER IF NOT EXISTS '${REPL_USER}'@'%' IDENTIFIED BY '${REPL_PASSWORD}';
    GRANT REPLICATION SLAVE ON *.* TO '${REPL_USER}'@'%';
    FLUSH PRIVILEGES;"
}

if [ "${MODE}" = "slave" ]; then
  if [ -z "${MASTER_HOST}" ]; then
    echo "MARIADB_MASTER_HOST is required when MARIADB_REPLICATION_MODE=slave" >&2
    exit 1
  fi
  if [ "${SERVER_ID}" -lt 2 ]; then
    echo "MARIADB_SERVER_ID must be >= 2 on secondaries (primary uses 1)" >&2
    exit 1
  fi

  write_slave_cnf

  if [ ! -d /var/lib/mysql/mysql ]; then
    wait_for_master
    ensure_repl_user_on_primary

    echo "Cloning databases from primary (first boot)..."
    # Replace baked-in schema inits with a live dump so the replica matches primary.
    find /docker-entrypoint-initdb.d -mindepth 1 -delete
    mariadb-dump \
      -h"${MASTER_HOST}" -P"${MASTER_PORT}" \
      -uroot -p"${MASTER_ROOT_PASSWORD}" \
      --single-transaction \
      --gtid \
      --routines --triggers --events \
      --all-databases \
      > /docker-entrypoint-initdb.d/000-clone-from-primary.sql

    cat > /docker-entrypoint-initdb.d/zzz-start-slave.sh <<EOF
#!/bin/bash
set -euo pipefail
mariadb -uroot -p"\${MARIADB_ROOT_PASSWORD}" -e "
  STOP SLAVE;
  CHANGE MASTER TO
    MASTER_HOST='${MASTER_HOST}',
    MASTER_PORT=${MASTER_PORT},
    MASTER_USER='${REPL_USER}',
    MASTER_PASSWORD='${REPL_PASSWORD}',
    MASTER_USE_GTID=slave_pos;
  START SLAVE;"
echo "Replica started (MASTER_HOST=${MASTER_HOST})"
EOF
    chmod +x /docker-entrypoint-initdb.d/zzz-start-slave.sh
  else
    # Existing datadir: ensure slave threads are running after boot
    cat > /docker-entrypoint-initdb.d/.keep 2>/dev/null || true
  fi
else
  rm -f /etc/mysql/conf.d/51-replication-slave.cnf
fi

# After mysqld is up on an existing slave volume, re-assert START SLAVE in background
if [ "${MODE}" = "slave" ] && [ -d /var/lib/mysql/mysql ]; then
  (
    for _ in $(seq 1 60); do
      if mariadb-admin ping -uroot -p"${ROOT_PASSWORD}" --silent 2>/dev/null; then
        mariadb -uroot -p"${ROOT_PASSWORD}" -e "
          CHANGE MASTER TO
            MASTER_HOST='${MASTER_HOST}',
            MASTER_PORT=${MASTER_PORT},
            MASTER_USER='${REPL_USER}',
            MASTER_PASSWORD='${REPL_PASSWORD}',
            MASTER_USE_GTID=slave_pos;
          START SLAVE;" 2>/dev/null || true
        exit 0
      fi
      sleep 2
    done
  ) &
fi

exec docker-entrypoint.sh "$@"
