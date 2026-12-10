#!/bin/sh
set -eu

# Wait for MariaDB before launching Auth. If zone-cache fill runs while the DB is
# down, Auth stays up with an empty cache and answers REFUSED until refresh.
LIB="$(dirname "$0")/../scripts/wait-for-mariadb-lib.sh"
# Image + CI bind-mount: /scripts/wait-for-mariadb-lib.sh
if [ ! -f "${LIB}" ]; then
  LIB="/scripts/wait-for-mariadb-lib.sh"
fi
if [ -f "${LIB}" ]; then
  # shellcheck disable=SC1090
  . "${LIB}"
  wait_for_mariadb
else
  echo "kumpedns-auth: wait-for-mariadb-lib.sh missing; skipping DB wait" >&2
fi

/usr/local/sbin/pdns_server-startup &
PDNS_PID=$!
export KUMPEDNS_AUTH_PID="${PDNS_PID}"

# Secondary: watch replicated restart_attempted_at and restart auth (no host port).
WATCH="/scripts/auth-restart-watch.sh"
if [ -f "${WATCH}" ] && [ -n "${MARIADB_SERVER_ID:-}" ] && [ -n "${KUMPEDNS_DB_PASSWORD:-}" ]; then
  chmod +x "${WATCH}" 2>/dev/null || true
  "${WATCH}" &
  echo "kumpedns-auth: DB restart watcher enabled (server_id=${MARIADB_SERVER_ID})" >&2
fi

/scripts/bootstrap-catalog.sh || echo "Catalog bootstrap deferred" >&2

wait "${PDNS_PID}"
