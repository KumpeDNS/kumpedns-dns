#!/bin/bash
# Unit tests for replica-recovery-lib.sh (no database required).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=../scripts/replica-recovery-lib.sh
. "${ROOT}/scripts/replica-recovery-lib.sh"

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

SAMPLE_BAD='***************
               Slave_IO_Running: Yes
              Slave_SQL_Running: No
                     Last_Errno: 1032
                 Last_SQL_Error: Could not execute Delete_rows_v1 event on table pdns.records; Can'\''t find record in '\''records'\'', Error_code: 1032; handler error HA_ERR_KEY_NOT_FOUND; the event'\''s master log mysql-bin.000031, end_log_pos 0, Gtid 1-1-329
                     Using_Gtid: Slave_Pos
                    Gtid_IO_Pos: 1-1-353
'

SAMPLE_IO_1236='               Slave_IO_Running: No
              Slave_SQL_Running: Yes
                     Last_Errno: 0
                 Last_IO_Errno: 1236
                 Last_IO_Error: Got fatal error 1236 from master when reading data from binary log: '\''Error: connecting slave requested to start from GTID 1-1-354, which is not in the master'\''s binlog'\''
                    Gtid_IO_Pos: 1-1-354
'

SAMPLE_OK='               Slave_IO_Running: Yes
              Slave_SQL_Running: Yes
                     Last_Errno: 0
                     Last_Error: 
                    Gtid_IO_Pos: 1-1-400
'

assert_eq "$(replica_gtid_increment '1-1-328')" '1-1-329' 'gtid increment'
assert_eq "$(replica_status_field "${SAMPLE_BAD}" "Last_Errno")" '1032' 'parse Last_Errno'
# Must use SQL error GTID 329, NOT Gtid_IO_Pos 353+1=354
assert_eq "$(replica_failed_gtid "${SAMPLE_BAD}")" '1-1-329' 'failed gtid from Last_SQL_Error not IO pos'
assert_eq "$(replica_failed_gtid "${SAMPLE_BAD}" "1-1-328")" '1-1-329' 'failed gtid prefers error text over live pos'
assert_eq "$(replica_plan_action "${SAMPLE_OK}" 10 0 '1032,1062' 1 3 0)" 'ok' 'healthy plan'
assert_eq "$(replica_plan_action "${SAMPLE_BAD}" 10 0 '1032,1062' 1 3 0)" 'skip 1-1-329' 'skip plan for 1032 uses 329'
assert_eq "$(replica_plan_action "${SAMPLE_IO_1236}" 10 0 '1032,1062' 1 3 0)" 'reclone' 'fatal 1236 reclones immediately'
assert_eq "$(replica_plan_action "${SAMPLE_BAD}" 1 1 '1032,1062' 1 5 1)" 'reclone' 'reclone when skip budget exhausted'
assert_eq "$(replica_plan_action "${SAMPLE_BAD}" 10 0 '1032,1062' 1 3 3)" 'reclone' 'reclone after fail streak'
assert_eq "$(replica_plan_action "${SAMPLE_BAD}" 0 0 '1032,1062' 0 5 1)" 'none' 'no reclone and no skip budget'

if [ "${fail}" -ne 0 ]; then
  echo "replica recovery unit tests failed" >&2
  exit 1
fi
echo "All replica recovery unit tests passed."
