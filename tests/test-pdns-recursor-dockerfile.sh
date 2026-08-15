#!/usr/bin/env bash
# Ensure Recursor 5.x YAML images still load KumpeDNS old-style settings
# (local-port=5301). YAML main config ignores recursor.d/*.conf.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
DF="${ROOT}/Dockerfile.pdns-recursor"

fail=0
assert_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*) echo "ok: ${msg}" ;;
    *)
      echo "FAIL: ${msg} (missing '${needle}')" >&2
      fail=1
      ;;
  esac
}

body="$(cat "${DF}")"
assert_contains "${body}" "pdns-recursor-54:" "pins Recursor 5.4 series"
assert_contains "${body}" "COPY pdns/recursor/recursor.conf /etc/powerdns/recursor.conf" \
  "installs old-style file as main recursor.conf (not only recursor.d)"
assert_contains "${body}" "rm -f /etc/powerdns/recursor.yml" \
  "removes YAML main so old-style config is used"

conf="$(cat "${ROOT}/pdns/recursor/recursor.conf")"
assert_contains "${conf}" "local-port=5301" "recursor listens on 5301 for dnsdist"

if [ "${fail}" -ne 0 ]; then
  echo "pdns-recursor dockerfile tests failed" >&2
  exit 1
fi
echo "All pdns-recursor dockerfile tests passed."
