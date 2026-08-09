#!/bin/bash
# Background loop: detect MariaDB replica failures and recover.
#
# Timeline (defaults):
#   - Starts when mysqld accepts connections (after optional START_DELAY, default 5s)
#   - First check immediately, then every MONITOR_INTERVAL (default 15s)
#   - On 1032/1062: advance gtid_slave_pos to the *failed SQL GTID* (not Gtid_IO_Pos)
#   - On 1236 / skip budget / fail streak: full reclone (AUTO_RECLONE default 1)
#
# Env (slave only):
#   MARIADB_REPLICA_AUTO_RECOVER=1
#   MARIADB_REPLICA_AUTO_RECLONE=1
#   MARIADB_REPLICA_MONITOR_INTERVAL=15
#   MARIADB_REPLICA_MONITOR_START_DELAY=5
#   MARIADB_REPLICA_MAX_EVENT_SKIPS=5
#   MARIADB_REPLICA_SKIP_ERRNOS=1032,1062
#   MARIADB_REPLICA_RECLONE_AFTER_FAILS=3
#   MARIADB_ROOT_PASSWORD
set -euo pipefail

LIB="${REPLICA_RECOVERY_LIB:-/usr/local/lib/kumpedns/replica-recovery-lib.sh}"
if [ -f "${LIB}" ]; then
  # shellcheck source=/dev/null
  . "${LIB}"
elif [ -f "$(dirname "$0")/replica-recovery-lib.sh" ]; then
  # shellcheck source=/dev/null
  . "$(dirname "$0")/replica-recovery-lib.sh"
else
  echo "replica-health-monitor: missing replica-recovery-lib.sh" >&2
  exit 1
fi

ROOT_PASSWORD="${MARIADB_ROOT_PASSWORD:-${MYSQL_ROOT_PASSWORD:-}}"
INTERVAL="${MARIADB_REPLICA_MONITOR_INTERVAL:-15}"
MAX_SKIPS="${MARIADB_REPLICA_MAX_EVENT_SKIPS:-5}"
SKIP_ERRNOS="${MARIADB_REPLICA_SKIP_ERRNOS:-1032,1062}"
AUTO_RECLONE="${MARIADB_REPLICA_AUTO_RECLONE:-1}"
RECLONE_AFTER="${MARIADB_REPLICA_RECLONE_AFTER_FAILS:-3}"
NEED_RECLONE_FLAG="${MARIADB_NEED_RECLONE_FLAG:-/var/lib/mysql/.kumpedns_need_reclone}"

if [ -z "${ROOT_PASSWORD}" ]; then
  echo "replica-health-monitor: MARIADB_ROOT_PASSWORD required" >&2
  exit 1
fi

skips=0
fail_streak=0
first_check=1
log() { echo "replica-health-monitor: $*"; }

sql() {
  # Prefer socket; -p on CLI is noisy but fine for recovery path
  mariadb -uroot -p"${ROOT_PASSWORD}" -e "$1" 2>/dev/null
}

wait_ready() {
  local i
  for i in $(seq 1 120); do
    if mariadb-admin ping -uroot -p"${ROOT_PASSWORD}" --silent 2>/dev/null; then
      return 0
    fi
    sleep 2
  done
  return 1
}

do_start_slave() {
  log "START SLAVE (threads stopped or lagging)"
  sql "START SLAVE;" || true
}

do_skip_gtid() {
  local gtid="$1"
  log "skipping broken SQL event: SET gtid_slave_pos='${gtid}' (skip ${skips}/${MAX_SKIPS})"
  sql "STOP SLAVE;"
  sql "SET GLOBAL gtid_slave_pos='${gtid}';"
  sql "START SLAVE;"
  skips=$((skips + 1))
}

do_request_reclone() {
  log "requesting full reclone (AUTO_RECLONE=${AUTO_RECLONE}); shutting down mysqld so container restarts with empty datadir dump"
  touch "${NEED_RECLONE_FLAG}" || true
  mariadb-admin -uroot -p"${ROOT_PASSWORD}" shutdown 2>/dev/null || true
  sleep 2
}

if ! wait_ready; then
  log "mysqld never became ready; exiting monitor"
  exit 0
fi

log "watching replication interval=${INTERVAL}s (auto_reclone=${AUTO_RECLONE} max_skips=${MAX_SKIPS} reclone_after_fails=${RECLONE_AFTER})"

while true; do
  if [ "${first_check}" -eq 1 ]; then
    first_check=0
  else
    sleep "${INTERVAL}"
  fi

  if ! mariadb-admin ping -uroot -p"${ROOT_PASSWORD}" --silent 2>/dev/null; then
    log "mysqld not reachable; waiting"
    continue
  fi

  status="$(sql "SHOW SLAVE STATUS\G" || true)"
  if [ -z "${status}" ]; then
    continue
  fi

  live_pos="$(sql "SELECT @@GLOBAL.gtid_slave_pos;" | tail -1 | tr -d '[:space:]' || true)"
  # Filter out header "@@GLOBAL.gtid_slave_pos" if present
  case "${live_pos}" in
    @@*|gtid_slave_pos*) live_pos="$(sql "SELECT @@GLOBAL.gtid_slave_pos AS p;" 2>/dev/null | tail -1 | tr -d '[:space:]' || true)" ;;
  esac

  plan="$(replica_plan_action "${status}" "${MAX_SKIPS}" "${skips}" "${SKIP_ERRNOS}" "${AUTO_RECLONE}" "${RECLONE_AFTER}" "${fail_streak}" "${live_pos}")"
  action="${plan%% *}"
  arg="${plan#* }"
  if [ "${arg}" = "${plan}" ]; then
    arg=""
  fi

  case "${action}" in
    ok)
      if [ "${fail_streak}" -ne 0 ]; then
        log "replication healthy again (cleared fail streak ${fail_streak})"
      fi
      fail_streak=0
      ;;
    start)
      fail_streak=$((fail_streak + 1))
      log "plan=start streak=${fail_streak} io=$(replica_status_field "${status}" "Slave_IO_Running") sql=$(replica_status_field "${status}" "Slave_SQL_Running") errno=$(replica_status_field "${status}" "Last_Errno")"
      do_start_slave
      ;;
    skip)
      fail_streak=$((fail_streak + 1))
      if [ -n "${arg}" ]; then
        do_skip_gtid "${arg}"
      else
        do_start_slave
      fi
      ;;
    reclone)
      log "plan=reclone streak=${fail_streak} skips=${skips} last_errno=$(replica_status_field "${status}" "Last_Errno") last_io_errno=$(replica_status_field "${status}" "Last_IO_Errno")"
      fail_streak=$((fail_streak + 1))
      if [ "${AUTO_RECLONE}" != "0" ]; then
        do_request_reclone
        exit 0
      else
        log "would reclone but MARIADB_REPLICA_AUTO_RECLONE=0"
      fi
      ;;
    none|*)
      io="$(replica_status_field "${status}" "Slave_IO_Running")"
      sql_r="$(replica_status_field "${status}" "Slave_SQL_Running")"
      if [ "${io}" != "Yes" ] || [ "${sql_r}" != "Yes" ]; then
        fail_streak=$((fail_streak + 1))
        log "no recovery action (io=${io} sql=${sql_r} errno=$(replica_status_field "${status}" "Last_Errno") streak=${fail_streak})"
      fi
      ;;
  esac
done
