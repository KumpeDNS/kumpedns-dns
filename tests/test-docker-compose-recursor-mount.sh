#!/usr/bin/env bash
# Guard CI compose against bind-mounting deleted config files (Docker creates dirs).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
COMPOSE="${ROOT}/docker-compose.yml"

fail=0
assert_contains() {
  case "$1" in *"$2"*) echo "ok: $3" ;; *)
    echo "FAIL: $3 (missing '$2')" >&2
    fail=1
    ;;
  esac
}
assert_not_contains() {
  case "$1" in *"$2"*)
    echo "FAIL: $3 (unexpected '$2')" >&2
    fail=1
    ;;
  *) echo "ok: $3" ;;
  esac
}

body="$(cat "${COMPOSE}")"
assert_contains "${body}" "pdns-recursor-54:5.4.5" "CI compose pins Recursor 5.4.5"
assert_contains "${body}" "recursor.yml:/etc/powerdns/recursor.yml" "CI mounts YAML recursor.yml"
assert_not_contains "${body}" "recursor.conf:" "CI must not mount deleted recursor.conf"
assert_not_contains "${body}" "recursor.d/kumpedns.conf" "CI must not mount kumpedns.conf include"
assert_contains "${body}" "pdns-auth-50:5.0.7" "CI compose pins Auth 5.0.7"
assert_contains "${body}" "wait-for-mariadb-lib.sh:/scripts/wait-for-mariadb-lib.sh" \
  "CI mounts wait-for-mariadb lib used by Auth entrypoint"

if [ -e "${ROOT}/pdns/recursor/recursor.conf" ]; then
  echo "FAIL: pdns/recursor/recursor.conf exists (file or dir); remove it" >&2
  fail=1
else
  echo "ok: no leftover recursor.conf path on host"
fi

if [ "${fail}" -ne 0 ]; then
  echo "docker-compose.yml recursor mount tests failed" >&2
  exit 1
fi
echo "All docker-compose.yml recursor mount tests passed."
