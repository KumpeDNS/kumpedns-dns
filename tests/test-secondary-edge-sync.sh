#!/bin/bash
# Unit tests for secondary-edge-sync-lib.sh (no database required).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=../scripts/secondary-edge-sync-lib.sh
. "${ROOT}/scripts/secondary-edge-sync-lib.sh"

fail=0
assert_eq() {
  local got="$1" want="$2" msg="$3"
  if [ "${got}" != "${want}" ]; then
    echo "FAIL: ${msg} (got='${got}' want='${want}')" >&2
    fail=1
  else
    echo "ok: ${msg}"
  fi
}

assert_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*) echo "ok: ${msg}" ;;
    *)
      echo "FAIL: ${msg} (missing '${needle}' in '${hay}')" >&2
      fail=1
      ;;
  esac
}

assert_eq "$(owner_fqdn www example.com.)" "www.example.com." "relative owner"
assert_eq "$(owner_fqdn @ example.com.)" "example.com." "apex @"
assert_eq "$(owner_fqdn '' example.com.)" "example.com." "empty owner → apex"
assert_eq "$(owner_fqdn WWW.Example.COM. example.com.)" "www.example.com." "absolute FQDN"
assert_eq "$(owner_fqdn 172161616 test.com.)" "172161616.test.com." "numeric label"

line=$(render_spoof_action_line "test.com." "host" "A" "172.16.2.251/32" "172.16.20.17")
assert_contains "${line}" 'makeRule("172.16.2.251/32")' "cidr makeRule"
assert_contains "${line}" 'QNameRule("host.test.com.")' "qname"
assert_contains "${line}" "DNSQType.A" "qtype A"
assert_contains "${line}" 'SpoofAction("172.16.20.17")' "spoof A"
assert_contains "${line}" "AndRule{" "AndRule table form"

cname=$(render_spoof_action_line "test.com." "www" "CNAME" "10.0.0.0/8" "cdn.example.com")
assert_contains "${cname}" 'SpoofCNAMEAction("cdn.example.com.")' "cname trailing dot"

unsupported=$(render_spoof_action_line "test.com." "mx" "MX" "10.0.0.0/8" "10 mail")
assert_eq "${unsupported}" "" "skip MX"

tmp=$(mktemp)
trap 'rm -f "${tmp}" "${tmp}.b"' EXIT
printf '%s\n' '-- generation=1' 'addAction(x)' '' >"${tmp}"
printf '%s\n' '-- generation=999' 'addAction(x)' '' >"${tmp}.b"
assert_eq "$(core_hash_from_file "${tmp}")" "$(core_hash_from_file "${tmp}.b")" "hash ignores generation"

if [ "${fail}" -ne 0 ]; then
  echo "secondary-edge-sync unit tests failed" >&2
  exit 1
fi
echo "All secondary-edge-sync unit tests passed."
