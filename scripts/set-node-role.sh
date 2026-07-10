#!/bin/sh
# Switch this node between primary and secondary roles.
# Usage: ./scripts/set-node-role.sh primary|secondary [primary-ip]
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
DNS_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${DNS_ROOT}/.env"
ROLE="${1:-}"
PRIMARY_IP="${2:-}"

if [ "${ROLE}" != "primary" ] && [ "${ROLE}" != "secondary" ]; then
  echo "Usage: $0 primary|secondary [primary-ip]" >&2
  exit 1
fi

if [ ! -f "${ENV_FILE}" ]; then
  cp "${DNS_ROOT}/.env.example" "${ENV_FILE}"
  echo "Created ${ENV_FILE} from .env.example"
fi

tmp="$(mktemp)"
trap 'rm -f "${tmp}"' EXIT INT TERM

while IFS= read -r line || [ -n "${line}" ]; do
  case "${line}" in
    KUMPEDNS_NODE_ROLE=*)
      printf 'KUMPEDNS_NODE_ROLE=%s\n' "${ROLE}" >> "${tmp}"
      ;;
    MARIADB_REPLICATION_MODE=*)
      if [ "${ROLE}" = "primary" ]; then
        printf 'MARIADB_REPLICATION_MODE=master\n' >> "${tmp}"
      else
        printf 'MARIADB_REPLICATION_MODE=slave\n' >> "${tmp}"
      fi
      ;;
    KUMPEDNS_PRIMARY_IP=*)
      if [ "${ROLE}" = "secondary" ] && [ -n "${PRIMARY_IP}" ]; then
        printf 'KUMPEDNS_PRIMARY_IP=%s\n' "${PRIMARY_IP}" >> "${tmp}"
      elif [ "${ROLE}" = "secondary" ]; then
        printf '%s\n' "${line}" >> "${tmp}"
      else
        printf 'KUMPEDNS_PRIMARY_IP=\n' >> "${tmp}"
      fi
      ;;
    MARIADB_MASTER_HOST=*)
      if [ "${ROLE}" = "secondary" ] && [ -n "${PRIMARY_IP}" ]; then
        printf 'MARIADB_MASTER_HOST=%s\n' "${PRIMARY_IP}" >> "${tmp}"
      elif [ "${ROLE}" = "secondary" ]; then
        printf '%s\n' "${line}" >> "${tmp}"
      else
        printf 'MARIADB_MASTER_HOST=\n' >> "${tmp}"
      fi
      ;;
    *)
      printf '%s\n' "${line}" >> "${tmp}"
      ;;
  esac
done < "${ENV_FILE}"

mv "${tmp}" "${ENV_FILE}"
trap - EXIT INT TERM

echo "Updated ${ENV_FILE}:"
grep -E '^(KUMPEDNS_NODE_ROLE|KUMPEDNS_PRIMARY_IP|MARIADB_REPLICATION_MODE|MARIADB_MASTER_HOST)=' "${ENV_FILE}" || true

echo ""
echo "Restart the stack to apply:"
echo "  cd ${DNS_ROOT} && docker compose --env-file .env down && docker compose --env-file .env up -d"

if [ "${ROLE}" = "secondary" ] && [ -z "${PRIMARY_IP}" ]; then
  echo ""
  echo "Warning: secondary role set without PRIMARY_IP. Set KUMPEDNS_PRIMARY_IP and MARIADB_MASTER_HOST in .env."
fi
