#!/usr/bin/env bash
# Unit tests for schema-migrate-lib.sh (no database required).
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=../scripts/schema-migrate-lib.sh
. "${ROOT}/scripts/schema-migrate-lib.sh"

fail=0
assert_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*) ;;
    *)
      echo "FAIL: ${msg}: missing '${needle}' in schema" >&2
      fail=1
      ;;
  esac
}

SCHEMA="$(cat "${ROOT}/mariadb/init/001-pdns-schema.sql")"
assert_contains "${SCHEMA}" "master TEXT" "domains.master is TEXT for multi-IP masters"
case "${SCHEMA}" in
  *master\ VARCHAR\(128\)*|*master\ VARCHAR\(1024\)*)
    echo "FAIL: schema still uses VARCHAR for master (row-size risk with options)" >&2
    fail=1
    ;;
esac

# Library exports expected helpers
type widen_pdns_domains_master_column >/dev/null
type pdns_domains_master_is_wide >/dev/null

# Migration SQL must use TEXT (not VARCHAR) to avoid ERROR 1118
MIGRATE_SRC="$(type widen_pdns_domains_master_column | tr '\n' ' ')"
case "${MIGRATE_SRC}" in
  *'MODIFY master TEXT'*) ;;
  *)
    echo "FAIL: widen helper must ALTER ... MODIFY master TEXT" >&2
    fail=1
    ;;
esac

if [ "${fail}" -ne 0 ]; then
  echo "schema migrate unit tests failed" >&2
  exit 1
fi
echo "All schema migrate unit tests passed."
