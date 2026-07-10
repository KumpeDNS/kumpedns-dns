#!/bin/sh
# Bootstrap KumpeDNS catalog zone (producer on primary, consumer on secondary).
set -eu

CATALOG_ZONE="${KUMPEDNS_CATALOG_ZONE:-bd909a5d-1234-5678-90ab-000000000001.kumpedns.}"
NODE_ROLE="${KUMPEDNS_NODE_ROLE:-primary}"
PRIMARY_IP="${KUMPEDNS_PRIMARY_IP:-pdns-auth}"

wait_for_pdns() {
  attempts=0
  while [ "${attempts}" -lt 60 ]; do
    if pdns_control rping >/dev/null 2>&1 || pdns_control ping >/dev/null 2>&1; then
      return 0
    fi
    attempts=$((attempts + 1))
    sleep 2
  done
  return 1
}

wait_for_pdns

if pdnsutil list-all-zones 2>/dev/null | grep -Fx "${CATALOG_ZONE}" >/dev/null; then
  echo "Catalog zone ${CATALOG_ZONE} already exists"
  exit 0
fi

if [ "${NODE_ROLE}" = "primary" ]; then
  echo "Creating catalog producer zone ${CATALOG_ZONE}"
  pdnsutil create-zone "${CATALOG_ZONE}" || true
  pdnsutil set-kind "${CATALOG_ZONE}" producer 2>/dev/null || \
    pdnsutil zone set-kind "${CATALOG_ZONE}" producer
else
  echo "Creating catalog consumer zone ${CATALOG_ZONE} from primary ${PRIMARY_IP}"
  pdnsutil create-secondary-zone "${CATALOG_ZONE}" "${PRIMARY_IP}" 2>/dev/null || \
    pdnsutil zone create-secondary "${CATALOG_ZONE}" "${PRIMARY_IP}"
  pdnsutil set-kind "${CATALOG_ZONE}" consumer 2>/dev/null || \
    pdnsutil zone set-kind "${CATALOG_ZONE}" consumer
  pdns_control retrieve "${CATALOG_ZONE}" || true
fi

echo "Catalog bootstrap complete"
