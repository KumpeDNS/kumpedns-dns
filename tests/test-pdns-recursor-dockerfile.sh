#!/usr/bin/env bash
# Recursor 5.4+ requires YAML; old-style settings are rejected by default.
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
assert_contains "${body}" "COPY pdns/recursor/recursor.yml /etc/powerdns/recursor.yml" \
  "installs YAML as main recursor.yml"
assert_contains "${body}" "rm -f /etc/powerdns/recursor.conf" \
  "removes old-style conf so YAML is authoritative"

yml="$(cat "${ROOT}/pdns/recursor/recursor.yml")"
assert_contains "${yml}" "0.0.0.0:5301" "recursor listens on 5301 for dnsdist"
assert_contains "${body}" "ensure-forward-zones-yml-lib.sh" \
  "ships list→YAML migrate helper for routing-init and entrypoint"

if [ "${fail}" -ne 0 ]; then
  echo "pdns-recursor dockerfile tests failed" >&2
  exit 1
fi
echo "All pdns-recursor dockerfile tests passed."
