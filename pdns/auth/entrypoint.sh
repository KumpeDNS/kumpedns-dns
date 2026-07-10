#!/bin/sh
set -eu

/usr/local/sbin/pdns_server-startup &
PDNS_PID=$!

/scripts/bootstrap-catalog.sh || echo "Catalog bootstrap deferred" >&2

wait "${PDNS_PID}"
