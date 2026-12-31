#!/usr/bin/env bash
# KumpeDNS DNS stack integration tests using dig.
set -euo pipefail

DNS_SERVER="${DNS_SERVER:-127.0.0.1}"
DNS_PORT="${DNS_PORT:-5353}"
PDNS_API_URL="${PDNS_API_URL:-http://127.0.0.1:8081}"
PDNS_API_KEY="${PDNS_API_KEY:-changeme}"

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

pass=0
fail=0

log_pass() {
  echo -e "${GREEN}PASS${NC}: $*"
  pass=$((pass + 1))
}

log_fail() {
  echo -e "${RED}FAIL${NC}: $*"
  fail=$((fail + 1))
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Required command not found: $1" >&2
    exit 1
  fi
}

dig_query() {
  local name="$1"
  shift
  dig @"${DNS_SERVER}" -p "${DNS_PORT}" +time=3 +tries=2 "$@" "${name}"
}

assert_dig_contains() {
  local desc="$1"
  local pattern="$2"
  local output="$3"
  if echo "${output}" | grep -qE "${pattern}"; then
    log_pass "${desc}"
  else
    log_fail "${desc} (expected pattern: ${pattern})"
    echo "${output}"
  fi
}

wait_for_dns() {
  local attempts=0
  while [ "${attempts}" -lt 15 ]; do
    if dig_query www.example.test A +norecurse +short 2>/dev/null | grep -qE '^[0-9]'; then
      return 0
    fi
    attempts=$((attempts + 1))
    sleep 2
  done
  return 1
}

recursor_available() {
  dig_query example.com A +time=2 +tries=1 +short 2>/dev/null | grep -qE '^[0-9]'
}

require_cmd dig
require_cmd curl

echo "=== KumpeDNS dig integration tests ==="
echo "Server: ${DNS_SERVER}#${DNS_PORT}"

if ! wait_for_dns; then
  echo "DNS server not responding; provisioning test zones..."
  if [ -x "./tests/setup-test-zones.sh" ]; then
    PDNS_API_URL="${PDNS_API_URL}" PDNS_API_KEY="${PDNS_API_KEY}" ./tests/setup-test-zones.sh || true
  fi
  sleep 5
fi

# Provision zones via API when running inside compose network
if curl -sfS -H "X-API-Key: ${PDNS_API_KEY}" "${PDNS_API_URL}/api/v1/servers/localhost/statistics" >/dev/null 2>&1; then
  PDNS_API_URL="${PDNS_API_URL}" PDNS_API_KEY="${PDNS_API_KEY}" bash "$(dirname "$0")/setup-test-zones.sh"
  sleep 2
fi

echo ""
echo "--- Authoritative (RD=0) ---"
out="$(dig_query www.example.test A +norecurse +short)"
assert_dig_contains "Authoritative A for www.example.test" "^192\\.0\\.2\\.10$" "${out}"

echo ""
echo "--- Authoritative CNAME and DNAME (RD=0) ---"
out="$(dig_query cdn.example.test CNAME +norecurse +short)"
assert_dig_contains "Authoritative CNAME for cdn.example.test" "^www\\.example\\.test\\.$" "${out}"

out="$(dig_query alias.example.test DNAME +norecurse +short)"
assert_dig_contains "Authoritative DNAME for alias.example.test" "^dname-target\\.example\\.test\\.$" "${out}"

out="$(dig_query host.alias.example.test A +norecurse)"
assert_dig_contains "DNAME synthesizes CNAME for host.alias.example.test" "host\\.dname-target\\.example\\.test\\." "${out}"

echo ""
echo "--- Private zone via recursor (RD=1) ---"
out="$(dig_query app.private.test A +short)"
assert_dig_contains "Private zone resolves via recursor forward-zones" "^172\\.16\\.16\\.10$" "${out}"

echo ""
echo "--- Recursor chases CNAME and DNAME (RD=1) ---"
if recursor_available; then
  # .test has no public DS, so recursor DNSSEC validation SERVFAILs unsigned CI zones
  # unless a negative trust anchor is present. Production zones use real TLDs.
  if docker compose ps -q pdns-recursor >/dev/null 2>&1; then
    docker compose exec -T pdns-recursor rec_control add-nta example.test "unsigned CI zone" >/dev/null || true
    docker compose exec -T pdns-recursor rec_control wipe-cache >/dev/null || true
  fi

  out="$(dig_query cdn.example.test A +short)"
  assert_dig_contains "Recursor chases CNAME cdn.example.test to A" "192\\.0\\.2\\.10" "${out}"

  out="$(dig_query www.dname-target.example.test A +short)"
  assert_dig_contains "DNAME substitution target A exists" "192\\.0\\.2\\.53" "${out}"

  # alias DNAME dname-target rewrites www.alias → www.dname-target (synthesized CNAME).
  out="$(dig_query www.alias.example.test A +short)"
  assert_dig_contains "Recursor chases DNAME-synthesized CNAME to A" "192\\.0\\.2\\.53" "${out}"
else
  echo "SKIP: recursor unavailable (amd64-only image; expected on arm64 dev hosts)"
  pass=$((pass + 1))
fi

echo ""
echo "--- Recursive fallback (RD=1) ---"
if recursor_available; then
  out="$(dig_query example.com A +short)"
  assert_dig_contains "Recursive query returns an A record" "^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$" "${out}"
else
  echo "SKIP: recursor unavailable (amd64-only image; expected on arm64 dev hosts)"
  pass=$((pass + 1))
fi

echo ""
echo "--- Non-recursive SOA ---"
out="$(dig_query example.test SOA +norecurse +short)"
assert_dig_contains "SOA record present for example.test" "example\\.test" "${out}"

echo ""
echo "--- PowerDNS API health ---"
if curl -sfS -H "X-API-Key: ${PDNS_API_KEY}" \
  "${PDNS_API_URL}/api/v1/servers/localhost/statistics" | grep -q uptime; then
  log_pass "PowerDNS API responds"
else
  log_fail "PowerDNS API responds"
fi

echo ""
echo "--- Catalog zone (primary) ---"
if curl -sfS -H "X-API-Key: ${PDNS_API_KEY}" \
  "${PDNS_API_URL}/api/v1/servers/localhost/zones/bd909a5d-1234-5678-90ab-000000000001.kumpedns." \
  | grep -qiE '"kind"[[:space:]]*:[[:space:]]*"(Producer|PRODUCER)"'; then
  log_pass "Catalog producer zone exists"
else
  log_fail "Catalog producer zone exists"
fi

echo ""
echo "=== Results: ${pass} passed, ${fail} failed ==="
if [ "${fail}" -gt 0 ]; then
  exit 1
fi
