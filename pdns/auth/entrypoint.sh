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

/scripts/bootstrap-catalog.sh || echo "Catalog bootstrap deferred" >&2

wait "${PDNS_PID}"
