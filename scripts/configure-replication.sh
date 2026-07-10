#!/bin/sh
# Configure MariaDB replication after primary is running (secondary nodes).
set -eu

ENV_FILE="${1:-.env}"
if [ -f "${ENV_FILE}" ]; then
  # shellcheck disable=SC1090
  . "${ENV_FILE}"
fi

MODE="${MARIADB_REPLICATION_MODE:-master}"
if [ "${MODE}" != "slave" ]; then
  echo "MariaDB replication mode is '${MODE}'; nothing to configure on this node."
  exit 0
fi

if [ -z "${MARIADB_MASTER_HOST:-}" ]; then
  echo "MARIADB_MASTER_HOST is required for slave replication" >&2
  exit 1
fi

echo "MariaDB slave replication is configured via docker-compose environment variables."
echo "Ensure the primary exposes port 3306 and replication user credentials match .env."
echo "Check replication status with:"
echo "  docker compose exec mariadb mariadb -uroot -p\"\${MARIADB_ROOT_PASSWORD}\" -e \"SHOW SLAVE STATUS\\G\""
