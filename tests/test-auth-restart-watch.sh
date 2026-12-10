#!/usr/bin/env bash
# Checks for pdns-auth DB-flag restart watcher (no host control port).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
SCRIPT="${ROOT}/scripts/auth-restart-watch.sh"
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

[ -f "${SCRIPT}" ] || {
  echo "FAIL: missing ${SCRIPT}" >&2
  exit 1
}
body="$(cat "${SCRIPT}")"
df="$(cat "${DF}")"
ep="$(cat "${EP}")"

assert_contains "${body}" "restart_attempted_at" "watcher reads restart_attempted_at"
assert_contains "${body}" "MARIADB_SERVER_ID" "watcher scopes to this server-id"
assert_contains "${body}" "pdns_control" "watcher quits auth via pdns_control"
assert_contains "${body}" "KUMPEDNS_AUTH_PID" "watcher signals supervised auth PID"
assert_contains "${df}" "auth-restart-watch.sh" "Dockerfile copies restart watcher"
assert_contains "${ep}" "auth-restart-watch.sh" "entrypoint starts restart watcher"
assert_contains "${ep}" "MARIADB_SERVER_ID" "entrypoint gates watcher on server-id"

# HTTP control port path should be gone
if printf '%s\n' "${ep}" | grep -q 'auth-control-http'; then
  echo "FAIL: entrypoint still references auth-control-http" >&2
  fail=1
else
  echo "ok: entrypoint no longer starts HTTP control"
fi

if [ "${fail}" -ne 0 ]; then
  echo "auth-restart-watch tests failed" >&2
  exit 1
fi
echo "All auth-restart-watch tests passed."
