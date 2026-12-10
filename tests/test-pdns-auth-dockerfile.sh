#!/usr/bin/env bash
# Auth image must wait for MariaDB before zone-cache fill.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
DF="${ROOT}/Dockerfile.pdns-auth"
EP="${ROOT}/pdns/auth/entrypoint.sh"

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
ep="$(cat "${EP}")"
assert_contains "${body}" "wait-for-mariadb-lib.sh" "Dockerfile copies wait-for-mariadb lib"
assert_contains "${body}" "auth-restart-watch.sh" "Dockerfile copies DB restart watcher"
assert_contains "${ep}" "wait_for_mariadb" "entrypoint waits for MariaDB before Auth start"
assert_contains "${ep}" "auth-restart-watch.sh" "entrypoint starts DB restart watcher"
assert_contains "${ep}" "KUMPEDNS_AUTH_PID" "entrypoint exports auth PID for restart watcher"

if [ "${fail}" -ne 0 ]; then
  echo "pdns-auth dockerfile/entrypoint tests failed" >&2
  exit 1
fi
echo "All pdns-auth dockerfile/entrypoint tests passed."
