#!/usr/bin/env bash
# Unit tests for promote-to-primary-lib.sh (no database required).
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=../scripts/promote-to-primary-lib.sh
. "${ROOT}/scripts/promote-to-primary-lib.sh"

fail=0
assert_eq() {
  local got="$1" want="$2" msg="$3"
  if [ "${got}" != "${want}" ]; then
    echo "FAIL: ${msg}: got='${got}' want='${want}'" >&2
    fail=1
  fi
}

SAMPLE_OK="$(
  cat <<'EOF'
*************************** 1. row ***************************
             Slave_IO_Running: Yes
            Slave_SQL_Running: Yes
        Seconds_Behind_Master: 0
                   Last_Errno: 0
               Last_IO_Errno: 0
             Master_Host: 172.16.0.10
EOF
)"

SAMPLE_LAG="$(
  cat <<'EOF'
             Slave_IO_Running: Yes
            Slave_SQL_Running: Yes
        Seconds_Behind_Master: 12
                   Last_Errno: 0
EOF
)"

SAMPLE_BROKEN="$(
  cat <<'EOF'
             Slave_IO_Running: Yes
            Slave_SQL_Running: No
        Seconds_Behind_Master: NULL
                   Last_Errno: 1032
EOF
)"

SAMPLE_NOT_REPLICA="$(
  cat <<'EOF'
EOF
)"

assert_eq "$(promote_decide "${SAMPLE_OK}" 0)" "ok" "healthy caught-up replica"
assert_eq "$(promote_decide "${SAMPLE_LAG}" 0)" "lag" "lagging replica"
assert_eq "$(promote_decide "${SAMPLE_LAG}" 15)" "ok" "lag within max"
assert_eq "$(promote_decide "${SAMPLE_BROKEN}" 0)" "broken" "SQL thread down"
assert_eq "$(promote_decide "${SAMPLE_NOT_REPLICA}" 0)" "not_replica" "empty status"

PROMOTE_SQL="$(promote_sql)"
case "${PROMOTE_SQL}" in
  *STOP\ SLAVE*RESET\ SLAVE\ ALL*read_only*OFF*) ;;
  *)
    echo "FAIL: promote_sql missing expected statements: ${PROMOTE_SQL}" >&2
    fail=1
    ;;
esac

OV="$(promote_volume_override_yaml "kumpedns-secondary")"
case "${OV}" in
  *external:\ true*kumpedns-secondary_mariadb-data*kumpedns-secondary_kumpedns-routing*) ;;
  *)
    echo "FAIL: volume override unexpected: ${OV}" >&2
    fail=1
    ;;
esac

if [ "${fail}" -ne 0 ]; then
  echo "promote-to-primary unit tests failed" >&2
  exit 1
fi
echo "All promote-to-primary unit tests passed."
