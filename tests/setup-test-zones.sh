#!/usr/bin/env bash
# Create test zones and records via the PowerDNS API for integration tests.
set -euo pipefail

PDNS_API_URL="${PDNS_API_URL:-http://pdns-auth:8081}"
PDNS_API_KEY="${PDNS_API_KEY:-changeme}"
CATALOG_ZONE="${KUMPEDNS_CATALOG_ZONE:-bd909a5d-1234-5678-90ab-000000000001.kumpedns.}"

api() {
  local method="$1"
  local path="$2"
  local data="${3:-}"
  if [ -n "${data}" ]; then
    curl -sfS -X "${method}" \
      -H "X-API-Key: ${PDNS_API_KEY}" \
      -H "Content-Type: application/json" \
      -d "${data}" \
      "${PDNS_API_URL}${path}"
  else
    curl -sfS -X "${method}" \
      -H "X-API-Key: ${PDNS_API_KEY}" \
      "${PDNS_API_URL}${path}"
  fi
}

wait_for_api() {
  local attempts=0
  until api GET /api/v1/servers/localhost/statistics >/dev/null 2>&1; do
    attempts=$((attempts + 1))
    if [ "${attempts}" -ge 60 ]; then
      echo "PowerDNS API not ready at ${PDNS_API_URL}" >&2
      exit 1
    fi
    sleep 2
  done
}

ensure_catalog_zone() {
  if api GET "/api/v1/servers/localhost/zones/${CATALOG_ZONE}" >/dev/null 2>&1; then
    echo "Catalog zone ${CATALOG_ZONE} already exists"
    return 0
  fi

  echo "Creating catalog producer zone ${CATALOG_ZONE}"
  api POST /api/v1/servers/localhost/zones \
    "{\"name\":\"${CATALOG_ZONE}\",\"kind\":\"PRODUCER\",\"nameservers\":[\"ns1.${CATALOG_ZONE}\"]}" >/dev/null
}

ensure_zone() {
  local zone="$1"

  if api GET "/api/v1/servers/localhost/zones/${zone}" >/dev/null 2>&1; then
    echo "Zone ${zone} already exists"
    return 0
  fi

  echo "Creating zone ${zone} (Primary, catalog member)"
  api POST /api/v1/servers/localhost/zones \
    "{\"name\":\"${zone}\",\"kind\":\"Primary\",\"catalog\":\"${CATALOG_ZONE}\",\"nameservers\":[\"ns1.${zone}\"]}" >/dev/null
}

patch_records() {
  local zone="$1"
  local payload="$2"
  api PATCH "/api/v1/servers/localhost/zones/${zone}" "${payload}" >/dev/null
}

wait_for_api
ensure_catalog_zone

ensure_zone "example.test."
ensure_zone "pvt.kumpe.app."
ensure_zone "kumpedns.internal."

patch_records "example.test." '{
  "rrsets": [
    {
      "name": "www.example.test.",
      "type": "A",
      "ttl": 60,
      "changetype": "REPLACE",
      "records": [{"content": "192.0.2.10", "disabled": false}]
    }
  ]
}'

patch_records "pvt.kumpe.app." '{
  "rrsets": [
    {
      "name": "test.pvt.kumpe.app.",
      "type": "A",
      "ttl": 60,
      "changetype": "REPLACE",
      "records": [{"content": "172.16.16.10", "disabled": false}]
    }
  ]
}'

patch_records "kumpedns.internal." '{
  "rrsets": [
    {
      "name": "ns.kumpedns.internal.",
      "type": "A",
      "ttl": 60,
      "changetype": "REPLACE",
      "records": [{"content": "127.0.0.1", "disabled": false}]
    }
  ]
}'

echo "Test zones provisioned"
