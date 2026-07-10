#!/usr/bin/env bash
# KumpeDNS catalog zone / secondary sync integration tests.
set -euo pipefail

PRIMARY_PDNS_API_URL="${PRIMARY_PDNS_API_URL:-http://127.0.0.1:8081}"
SECONDARY_PDNS_API_URL="${SECONDARY_PDNS_API_URL:-}"
PDNS_API_KEY="${PDNS_API_KEY:-changeme}"
CATALOG_ZONE="${KUMPEDNS_CATALOG_ZONE:-bd909a5d-1234-5678-90ab-000000000001.kumpedns.}"
TEST_ZONE="${CATALOG_TEST_ZONE:-catalog-sync.test.}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass=0
fail=0
skip=0

log_pass() {
  echo -e "${GREEN}PASS${NC}: $*"
  pass=$((pass + 1))
}

log_fail() {
  echo -e "${RED}FAIL${NC}: $*"
  fail=$((fail + 1))
}

log_skip() {
  echo -e "${YELLOW}SKIP${NC}: $*"
  skip=$((skip + 1))
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Required command not found: $1" >&2
    exit 1
  fi
}

api() {
  local base_url="$1"
  local method="$2"
  local path="$3"
  local data="${4:-}"

  if [ -n "${data}" ]; then
    curl -sfS -X "${method}" \
      -H "X-API-Key: ${PDNS_API_KEY}" \
      -H "Content-Type: application/json" \
      -d "${data}" \
      "${base_url}${path}"
  else
    curl -sfS -X "${method}" \
      -H "X-API-Key: ${PDNS_API_KEY}" \
      "${base_url}${path}"
  fi
}

wait_for_api() {
  local base_url="$1"
  local label="$2"
  local attempts=0

  while [ "${attempts}" -lt 60 ]; do
    if api "${base_url}" GET /api/v1/servers/localhost/statistics >/dev/null 2>&1; then
      return 0
    fi
    attempts=$((attempts + 1))
    sleep 2
  done

  log_fail "${label} PowerDNS API not ready at ${base_url}"
  return 1
}

delete_zone_if_exists() {
  local base_url="$1"
  local zone="$2"
  api "${base_url}" DELETE "/api/v1/servers/localhost/zones/${zone}" >/dev/null 2>&1 || true
}

require_cmd curl

echo "=== KumpeDNS catalog sync integration tests ==="
echo "Primary API: ${PRIMARY_PDNS_API_URL}"
echo "Secondary API: ${SECONDARY_PDNS_API_URL:-<not configured>}"
echo "Catalog zone: ${CATALOG_ZONE}"
echo "Test zone: ${TEST_ZONE}"
echo ""

if ! wait_for_api "${PRIMARY_PDNS_API_URL}" "Primary"; then
  exit 1
fi
log_pass "Primary PowerDNS API responds"

echo ""
echo "--- Catalog producer zone (primary) ---"
if api "${PRIMARY_PDNS_API_URL}" GET "/api/v1/servers/localhost/zones/${CATALOG_ZONE}" \
  | grep -qiE '"kind"[[:space:]]*:[[:space:]]*"(Producer|PRODUCER)"'; then
  log_pass "Catalog producer zone exists on primary"
else
  log_fail "Catalog producer zone missing or wrong kind on primary"
fi

echo ""
echo "--- Catalog member zone provisioning (primary) ---"
delete_zone_if_exists "${PRIMARY_PDNS_API_URL}" "${TEST_ZONE}"

api "${PRIMARY_PDNS_API_URL}" POST /api/v1/servers/localhost/zones \
  "{\"name\":\"${TEST_ZONE}\",\"kind\":\"Primary\",\"catalog\":\"${CATALOG_ZONE}\",\"nameservers\":[\"ns1.${TEST_ZONE}\"]}" \
  >/dev/null
log_pass "Created catalog member zone on primary"

api "${PRIMARY_PDNS_API_URL}" PATCH "/api/v1/servers/localhost/zones/${TEST_ZONE}" \
  '{"rrsets":[{"name":"sync.catalog-sync.test.","type":"A","ttl":60,"changetype":"REPLACE","records":[{"content":"192.0.2.99","disabled":false}]}]}' \
  >/dev/null
log_pass "Published A record on primary zone"

if api "${PRIMARY_PDNS_API_URL}" GET "/api/v1/servers/localhost/zones/${TEST_ZONE}" \
  | grep -q '192.0.2.99'; then
  log_pass "Primary zone record visible via API"
else
  log_fail "Primary zone record not visible via API"
fi

echo ""
echo "--- Secondary catalog consumer sync ---"
if [ -z "${SECONDARY_PDNS_API_URL}" ]; then
  log_skip "Secondary API URL not set (set SECONDARY_PDNS_API_URL to run full sync test)"
else
  if ! wait_for_api "${SECONDARY_PDNS_API_URL}" "Secondary"; then
    exit 1
  fi
  log_pass "Secondary PowerDNS API responds"

  if api "${SECONDARY_PDNS_API_URL}" GET "/api/v1/servers/localhost/zones/${CATALOG_ZONE}" \
    | grep -qiE '"kind"[[:space:]]*:[[:space:]]*"(Consumer|CONSUMER)"'; then
    log_pass "Catalog consumer zone exists on secondary"
  else
    log_fail "Catalog consumer zone missing or wrong kind on secondary"
  fi

  attempts=0
  synced=0
  while [ "${attempts}" -lt 30 ]; do
    if api "${SECONDARY_PDNS_API_URL}" GET "/api/v1/servers/localhost/zones/${TEST_ZONE}" \
      | grep -q '192.0.2.99'; then
      synced=1
      break
    fi
    attempts=$((attempts + 1))
    sleep 2
  done

  if [ "${synced}" -eq 1 ]; then
    log_pass "Secondary received catalog member zone and record within timeout"
  else
    log_fail "Secondary did not receive zone ${TEST_ZONE} within 60s"
  fi
fi

echo ""
echo "--- Cleanup ---"
delete_zone_if_exists "${PRIMARY_PDNS_API_URL}" "${TEST_ZONE}"
log_pass "Removed test zone from primary"

echo ""
echo "=== Results: ${pass} passed, ${fail} failed, ${skip} skipped ==="
if [ "${fail}" -gt 0 ]; then
  exit 1
fi
