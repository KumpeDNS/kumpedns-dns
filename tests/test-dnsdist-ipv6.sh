#!/usr/bin/env bash
# dnsdist must accept IPv6 queries when the container/network has IPv6.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
CONF="${ROOT}/dnsdist/dnsdist.conf"

fail=0
assert_contains() {
  case "$1" in *"$2"*) echo "ok: $3" ;; *)
    echo "FAIL: $3 (missing '$2')" >&2
    fail=1
    ;;
  esac
}

body="$(cat "${CONF}")"
assert_contains "${body}" "0.0.0.0" "dnsdist still listens on IPv4"
assert_contains "${body}" "[::]" "dnsdist listens on IPv6"
assert_contains "${body}" "pcall" "IPv6 bind is optional so IPv4-only Docker still starts"
assert_contains "${body}" "::/0" "dnsdist ACL still allows IPv6 clients"

if [ "${fail}" -ne 0 ]; then
  echo "dnsdist IPv6 listen tests failed" >&2
  exit 1
fi
echo "All dnsdist IPv6 listen tests passed."
