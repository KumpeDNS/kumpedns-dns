#!/bin/sh
set -eu

# Wait for MariaDB before launching Auth. If zone-cache fill runs while the DB is
# down, Auth stays up with an empty cache and answers REFUSED until refresh.
LIB="$(dirname "$0")/../scripts/wait-for-mariadb-lib.sh"
# In the image, scripts live under /scripts and this file is /entrypoint.sh.
if [ ! -f "${LIB}" ]; then
  LIB="/scripts/wait-for-mariadb-lib.sh"
fi
# shellcheck disable=SC1090
. "${LIB}"
wait_for_mariadb

/usr/local/sbin/pdns_server-startup &
PDNS_PID=$!

/scripts/bootstrap-catalog.sh || echo "Catalog bootstrap deferred" >&2

wait "${PDNS_PID}"
