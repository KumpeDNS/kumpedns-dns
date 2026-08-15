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
  # Fallback if someone mounts entrypoint without the lib (should not happen in CI).
  echo "kumpedns-auth: wait-for-mariadb-lib.sh missing; inline TCP wait" >&2
  host="${GMYSQL_HOST:-mariadb}"
  port="${GMYSQL_PORT:-3306}"
  i=0
  while [ "${i}" -lt 90 ]; do
    if (echo >/dev/tcp/"${host}"/"${port}") >/dev/null 2>&1; then
      break
    fi
    i=$((i + 1))
    sleep 1
  done
fi

/usr/local/sbin/pdns_server-startup &
PDNS_PID=$!

/scripts/bootstrap-catalog.sh || echo "Catalog bootstrap deferred" >&2

wait "${PDNS_PID}"
