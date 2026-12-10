#!/bin/sh
# Watch replicated kumpedns.cluster_nodes.restart_attempted_at for this server-id.
# When the primary signals a restart (DB flag), quit pdns-auth so Docker restarts it.
# No host port required — uses MariaDB replication the secondary already has.
set -eu

INTERVAL="${AUTH_RESTART_POLL_SEC:-5}"
MARKER="${AUTH_RESTART_MARKER:-/var/lib/powerdns/.kumpedns_last_auth_restart}"
SERVER_ID="${MARIADB_SERVER_ID:-}"
DB_HOST="${MARIADB_HOST:-mariadb}"
DB_PORT="${MARIADB_PORT:-3306}"
DB_USER="${KUMPEDNS_DB_USER:-kumpedns}"
DB_PASS="${KUMPEDNS_DB_PASSWORD:-}"
DB_NAME="${KUMPEDNS_DATABASE:-kumpedns}"

if [ -z "${SERVER_ID}" ] || [ -z "${DB_PASS}" ]; then
  echo "kumpedns-auth-restart: MARIADB_SERVER_ID / KUMPEDNS_DB_PASSWORD unset; watcher disabled" >&2
  exit 0
fi

if ! command -v mariadb >/dev/null 2>&1 && ! command -v mysql >/dev/null 2>&1; then
  echo "kumpedns-auth-restart: mariadb/mysql client missing; watcher disabled" >&2
  exit 0
fi

MYSQL_BIN="mariadb"
command -v mariadb >/dev/null 2>&1 || MYSQL_BIN="mysql"

query_ts() {
  "${MYSQL_BIN}" -h"${DB_HOST}" -P"${DB_PORT}" -u"${DB_USER}" -p"${DB_PASS}" \
    -Nse "SELECT COALESCE(UNIX_TIMESTAMP(restart_attempted_at),0) FROM ${DB_NAME}.cluster_nodes WHERE server_id=${SERVER_ID} LIMIT 1" \
    2>/dev/null || echo "0"
}

last=0
if [ -f "${MARKER}" ]; then
  last="$(cat "${MARKER}" 2>/dev/null || echo 0)"
fi

echo "kumpedns-auth-restart: watching server_id=${SERVER_ID} every ${INTERVAL}s" >&2

while true; do
  sleep "${INTERVAL}"
  ts="$(query_ts)"
  case "${ts}" in
    ''|*[!0-9]*) ts=0 ;;
  esac
  if [ "${ts}" -le 0 ]; then
    continue
  fi
  if [ "${ts}" -le "${last}" ]; then
    continue
  fi

  echo "kumpedns-auth-restart: new restart_attempted_at=${ts} (was ${last}); restarting auth" >&2
  mkdir -p "$(dirname "${MARKER}")"
  printf '%s\n' "${ts}" > "${MARKER}"

  if command -v pdns_control >/dev/null 2>&1; then
    pdns_control quit >/dev/null 2>&1 || true
  fi
  if [ -n "${KUMPEDNS_AUTH_PID:-}" ]; then
    kill -TERM "${KUMPEDNS_AUTH_PID}" 2>/dev/null || true
  fi
  # Entrypoint wait() will exit; Docker restart policy brings auth back.
  exit 0
done
