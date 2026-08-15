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

GTID_MARKER="/var/lib/mysql/.kumpedns_gtid_slave_pos"
SLAVE_BOOTSTRAP_FLAG="/var/lib/mysql/.kumpedns_start_slave"
REPLICA_CONFIGURED_FLAG="/var/lib/mysql/.kumpedns_replica_configured"

write_slave_cnf() {
  cat > /etc/mysql/conf.d/51-replication-slave.cnf <<EOF
[mysqld]
server-id=${SERVER_ID}
relay-log=relay-bin
read_only=1
# Avoid replaying GTIDs already loaded via the bootstrap dump.
gtid_strict_mode=0
EOF
}

wait_for_master() {
  echo "Waiting for primary MariaDB at ${MASTER_HOST}:${MASTER_PORT}..."
  for _ in $(seq 1 150); do
    if mariadb-admin ping -h"${MASTER_HOST}" -P"${MASTER_PORT}" -uroot -p"${MASTER_ROOT_PASSWORD}" --silent; then
      return 0
    fi
    sleep 2
  done
  echo "Primary MariaDB not reachable at ${MASTER_HOST}:${MASTER_PORT}" >&2
  echo "Check PRIMARY_HOST, MARIADB_ROOT_PASSWORD (join secrets), and primary 3306 firewall/bind." >&2
  return 1
}

ensure_repl_user_on_primary() {
  mariadb -h"${MASTER_HOST}" -P"${MASTER_PORT}" -uroot -p"${MASTER_ROOT_PASSWORD}" -e "
    CREATE USER IF NOT EXISTS '${REPL_USER}'@'%' IDENTIFIED BY '${REPL_PASSWORD}';
    GRANT REPLICATION SLAVE ON *.* TO '${REPL_USER}'@'%';
    FLUSH PRIVILEGES;"
}

master_gtid_pos() {
  mariadb -h"${MASTER_HOST}" -P"${MASTER_PORT}" -uroot -p"${MASTER_ROOT_PASSWORD}" -Nse \
    "SELECT @@GLOBAL.gtid_current_pos"
}

extract_gtid_from_dump() {
  # mariadb-dump --gtid emits: SET GLOBAL gtid_slave_pos='domain-server-seq';
  # That position is consistent with --single-transaction snapshot (dump START).
  dump_file="$1"
  sed -n "s/.*SET GLOBAL gtid_slave_pos='\\([^']*\\)'.*/\\1/p" "${dump_file}" | head -1
}

prepare_first_boot_clone() {
  wait_for_master
  ensure_repl_user_on_primary

  echo "Cloning databases from primary (first boot)..."
  # Replace baked-in schema inits with a live dump so the replica matches primary.
  find /docker-entrypoint-initdb.d -mindepth 1 -delete

  # Critical: GTID must match the dump snapshot (start of --single-transaction),
  # NOT gtid_current_pos after the dump completes. Using a post-dump GTID skips
  # binlog events for rows that never made the snapshot → later DELETE fails
  # with 1032 HA_ERR_KEY_NOT_FOUND on pdns.records.
  DUMP_FILE=/docker-entrypoint-initdb.d/000-clone-from-primary.sql
  mariadb-dump \
    -h"${MASTER_HOST}" -P"${MASTER_PORT}" \
    -uroot -p"${MASTER_ROOT_PASSWORD}" \
    --single-transaction \
    --gtid \
    --routines --triggers --events \
    --all-databases \
    > "${DUMP_FILE}"

  GTID_POS="$(extract_gtid_from_dump "${DUMP_FILE}")"
  if [ -z "${GTID_POS}" ]; then
    # Fallback: capture current pos only if dump did not embed GTID (shouldn't happen with --gtid).
    GTID_POS="$(master_gtid_pos)"
    echo "WARNING: dump had no gtid_slave_pos; falling back to primary gtid_current_pos=${GTID_POS}" >&2
  fi
  if [ -z "${GTID_POS}" ]; then
    echo "Failed to determine gtid_slave_pos for replica bootstrap" >&2
    exit 1
  fi
  echo "Clone dump GTID (snapshot cursor): ${GTID_POS}"

  # Persist GTID into the data dir during init (survives temp → real server restart).
  cat > /docker-entrypoint-initdb.d/001-set-gtid-and-marker.sh <<EOS
#!/bin/bash
set -euo pipefail
# Dump applied above; pin replica cursor so binlog events already in the dump are not re-applied.
mariadb -uroot -p"\${MARIADB_ROOT_PASSWORD}" -e "SET GLOBAL gtid_slave_pos='${GTID_POS}';"
echo '${GTID_POS}' > ${GTID_MARKER}
touch ${SLAVE_BOOTSTRAP_FLAG}
# Official healthcheck user is wiped by --all-databases dump; recreate it so
# healthcheck.sh works (or compose may use root ping instead).
mariadb -uroot -p"\${MARIADB_ROOT_PASSWORD}" -e "
  CREATE USER IF NOT EXISTS 'healthcheck'@'localhost' IDENTIFIED BY 'healthcheck';
  CREATE USER IF NOT EXISTS 'healthcheck'@'127.0.0.1' IDENTIFIED BY 'healthcheck';
  GRANT USAGE ON *.* TO 'healthcheck'@'localhost';
  GRANT USAGE ON *.* TO 'healthcheck'@'127.0.0.1';
  FLUSH PRIVILEGES;" 2>/dev/null || true
echo "Recorded gtid_slave_pos=${GTID_POS} for post-start slave"
EOS
  chmod +x /docker-entrypoint-initdb.d/001-set-gtid-and-marker.sh
}

start_slave_after_ready() {
  (
    for _ in $(seq 1 90); do
      if mariadb-admin ping -h127.0.0.1 -uroot -p"${ROOT_PASSWORD}" --silent 2>/dev/null; then
        break
      fi
      sleep 2
    done
    if ! mariadb-admin ping -h127.0.0.1 -uroot -p"${ROOT_PASSWORD}" --silent 2>/dev/null; then
      echo "Replica bootstrap: local mysqld never became ready" >&2
      exit 0
    fi

    # First boot only: SET gtid + CHANGE MASTER + START.
    # Subsequent boots must NOT RESET SLAVE / re-pin the bootstrap GTID — that
    # rewinds the replica and re-applies events (logs show this loop on restart).
    if [ -f "${SLAVE_BOOTSTRAP_FLAG}" ]; then
      GTID_POS=""
      if [ -f "${GTID_MARKER}" ]; then
        GTID_POS="$(tr -d '[:space:]' < "${GTID_MARKER}")"
      fi
      if [ -n "${GTID_POS}" ]; then
        echo "First-boot replica configure with gtid_slave_pos=${GTID_POS}"
        mariadb -uroot -p"${ROOT_PASSWORD}" -e "
          STOP SLAVE;
          RESET SLAVE ALL;
          SET GLOBAL gtid_slave_pos='${GTID_POS}';
          CHANGE MASTER TO
            MASTER_HOST='${MASTER_HOST}',
            MASTER_PORT=${MASTER_PORT},
            MASTER_USER='${REPL_USER}',
            MASTER_PASSWORD='${REPL_PASSWORD}',
            MASTER_USE_GTID=slave_pos;
          START SLAVE;"
      else
        echo "First-boot replica configure (no GTID marker; using existing gtid_slave_pos)"
        mariadb -uroot -p"${ROOT_PASSWORD}" -e "
          STOP SLAVE;
          CHANGE MASTER TO
            MASTER_HOST='${MASTER_HOST}',
            MASTER_PORT=${MASTER_PORT},
            MASTER_USER='${REPL_USER}',
            MASTER_PASSWORD='${REPL_PASSWORD}',
            MASTER_USE_GTID=slave_pos;
          START SLAVE;"
      fi
      rm -f "${SLAVE_BOOTSTRAP_FLAG}"
      touch "${REPLICA_CONFIGURED_FLAG}"
      echo "Replica started (MASTER_HOST=${MASTER_HOST})"
      mariadb -uroot -p"${ROOT_PASSWORD}" -e "SHOW SLAVE STATUS\G" | grep -E 'Slave_IO_Running|Slave_SQL_Running|Last_Errno|Last_Error|Using_Gtid|Gtid_IO_Pos|Executed_Gtid_Set' || true
      exit 0
    fi

    # Already bootstrapped: never reset GTID. Only ensure slave threads run.
    # If master.info was lost, re-attach without rewinding gtid_slave_pos.
    MASTER_CFG="$(mariadb -uroot -p"${ROOT_PASSWORD}" -e "SHOW SLAVE STATUS\G" 2>/dev/null | sed -n 's/^[[:space:]]*Master_Host:[[:space:]]*//p' | head -1 || true)"
    if [ -z "${MASTER_CFG}" ]; then
      echo "Replica master not configured; CHANGE MASTER using existing gtid_slave_pos"
      mariadb -uroot -p"${ROOT_PASSWORD}" -e "
        STOP SLAVE;
        CHANGE MASTER TO
          MASTER_HOST='${MASTER_HOST}',
          MASTER_PORT=${MASTER_PORT},
          MASTER_USER='${REPL_USER}',
          MASTER_PASSWORD='${REPL_PASSWORD}',
          MASTER_USE_GTID=slave_pos;
        START SLAVE;"
      touch "${REPLICA_CONFIGURED_FLAG}"
    else
      mariadb -uroot -p"${ROOT_PASSWORD}" -e "START SLAVE;" 2>/dev/null || true
      echo "Replica START SLAVE issued (existing datadir; master=${MASTER_CFG}; GTID not rewritten)"
    fi
    mariadb -uroot -p"${ROOT_PASSWORD}" -e "SHOW SLAVE STATUS\G" | grep -E 'Slave_IO_Running|Slave_SQL_Running|Last_Errno|Last_Error|Using_Gtid|Gtid_IO_Pos' || true
  ) &
}

start_replica_health_monitor() {
  if [ "${MARIADB_REPLICA_AUTO_RECOVER:-1}" != "1" ]; then
    echo "Replica auto-recover monitor disabled (MARIADB_REPLICA_AUTO_RECOVER!=1)"
    return 0
  fi
  if ! command -v replica-health-monitor.sh >/dev/null 2>&1 && [ ! -x /usr/local/bin/replica-health-monitor.sh ]; then
    echo "replica-health-monitor.sh not found; skipping auto-recover" >&2
    return 0
  fi
  (
    # Short settle only — monitor itself waits for mysqld and checks immediately.
    sleep "${MARIADB_REPLICA_MONITOR_START_DELAY:-5}"
    exec /usr/local/bin/replica-health-monitor.sh
  ) &
  echo "Replica auto-recover monitor scheduled (reclone=${MARIADB_REPLICA_AUTO_RECLONE:-1}, first check ~${MARIADB_REPLICA_MONITOR_START_DELAY:-5}s after start)"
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

  NEED_RECLONE_FLAG="${MARIADB_NEED_RECLONE_FLAG:-/var/lib/mysql/.kumpedns_need_reclone}"
  if [ -f "${NEED_RECLONE_FLAG}" ]; then
    if [ "${MARIADB_REPLICA_AUTO_RECLONE:-1}" != "0" ]; then
      echo "Auto-reclone flag present — purging datadir for a fresh clone from primary"
      # Keep the flag file name only until purge completes; wipe everything under data dir.
      find /var/lib/mysql -mindepth 1 -delete 2>/dev/null || rm -rf /var/lib/mysql/* /var/lib/mysql/.[!.]* 2>/dev/null || true
    else
      echo "WARNING: ${NEED_RECLONE_FLAG} exists but MARIADB_REPLICA_AUTO_RECLONE=0; leave data in place" >&2
      rm -f "${NEED_RECLONE_FLAG}"
    fi
  fi

  if [ ! -d /var/lib/mysql/mysql ]; then
    prepare_first_boot_clone
  fi

  # Real mysqld is started by docker-entrypoint after init; configure/start slave then.
  start_slave_after_ready
  start_replica_health_monitor
else
  rm -f /etc/mysql/conf.d/51-replication-slave.cnf
  # Existing volumes skip /docker-entrypoint-initdb.d — apply idempotent schema fixes.
  (
    # shellcheck source=/dev/null
    if [ -f /usr/local/lib/kumpedns/schema-migrate-lib.sh ]; then
      . /usr/local/lib/kumpedns/schema-migrate-lib.sh
    elif [ -f /docker-entrypoint-initdb.d/../lib/schema-migrate-lib.sh ]; then
      . /docker-entrypoint-initdb.d/../lib/schema-migrate-lib.sh
    fi
    if ! command -v widen_pdns_domains_master_column >/dev/null 2>&1; then
      echo "schema-migrate: widen helper missing; skip" >&2
      exit 0
    fi
          echo "schema-migrate: waiting for mysqld to widen pdns.domains.master if needed"
    for _ in $(seq 1 90); do
      if mariadb-admin ping -h127.0.0.1 -uroot -p"${ROOT_PASSWORD}" --silent 2>/dev/null; then
        if pdns_domains_master_is_wide "${ROOT_PASSWORD}"; then
          echo "schema-migrate: pdns.domains.master already TEXT/wide"
          exit 0
        fi
        if widen_pdns_domains_master_column "${ROOT_PASSWORD}"; then
          echo "schema-migrate: widened pdns.domains.master to TEXT"
          exit 0
        fi
      fi
      sleep 2
    done
    echo "schema-migrate: WARNING timed out waiting to widen domains.master" >&2
  ) &
fi

exec docker-entrypoint.sh "$@"
