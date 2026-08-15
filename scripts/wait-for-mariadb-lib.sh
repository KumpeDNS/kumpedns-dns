#!/bin/sh
# Wait until MariaDB accepts TCP connections (Auth zone-cache fill needs this).
# Sourced by pdns-auth entrypoint; unit-tested via tests/test-wait-for-mariadb.sh.
#
# IMPORTANT: PowerDNS images use dash as /bin/sh. Bash's /dev/tcp is NOT available
# in dash — probing must use bash -c, nc, or python3.

tcp_probe() {
  # Usage: tcp_probe HOST PORT — return 0 if TCP connect succeeds.
  host="$1"
  port="$2"
  # bash /dev/tcp (works even when this script is sourced by dash)
  if command -v bash >/dev/null 2>&1; then
    if bash -c 'echo >"/dev/tcp/'"${host}"'/'"${port}"'"' >/dev/null 2>&1; then
      return 0
    fi
  fi
  if command -v nc >/dev/null 2>&1; then
    if nc -z "${host}" "${port}" >/dev/null 2>&1; then
      return 0
    fi
  fi
  if command -v python3 >/dev/null 2>&1; then
    if KUMPEDNS_TCP_HOST="${host}" KUMPEDNS_TCP_PORT="${port}" python3 -c \
      'import os,socket; socket.create_connection((os.environ["KUMPEDNS_TCP_HOST"], int(os.environ["KUMPEDNS_TCP_PORT"])), 2).close()' \
      >/dev/null 2>&1; then
      return 0
    fi
  fi
  return 1
}

wait_for_tcp() {
  # Usage: wait_for_tcp HOST PORT [TIMEOUT_SEC]
  host="$1"
  port="$2"
  timeout_sec="${3:-90}"
  i=0
  while [ "${i}" -lt "${timeout_sec}" ]; do
    if tcp_probe "${host}" "${port}"; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

wait_for_mariadb() {
  # Usage: wait_for_mariadb [HOST] [PORT] [TIMEOUT_SEC]
  host="${1:-${GMYSQL_HOST:-mariadb}}"
  port="${2:-${GMYSQL_PORT:-3306}}"
  timeout_sec="${3:-${KUMPEDNS_WAIT_MARIADB_SEC:-90}}"
  echo "kumpedns-auth: waiting for MariaDB at ${host}:${port} (timeout ${timeout_sec}s)"
  if wait_for_tcp "${host}" "${port}" "${timeout_sec}"; then
    echo "kumpedns-auth: MariaDB is accepting connections"
    return 0
  fi
  echo "kumpedns-auth: timed out waiting for MariaDB ${host}:${port}" >&2
  return 1
}
