#!/bin/bash
# Pure helpers for MariaDB replica auto-recovery (sourced by monitor + unit tests).
# shellcheck shell=bash

# Extract "Field: value" from SHOW SLAVE STATUS\G text.
replica_status_field() {
  local status_text="$1"
  local field="$2"
  printf '%s\n' "${status_text}" | sed -n "s/^[[:space:]]*${field}:[[:space:]]*//p" | head -1
}

# Next sequence in domain-server-seq (e.g. 1-1-328 -> 1-1-329).
replica_gtid_increment() {
  local gtid="$1"
  local domain server seq rest
  domain="${gtid%%-*}"
  rest="${gtid#*-}"
  server="${rest%%-*}"
  seq="${rest#*-}"
  if ! [[ "${seq}" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  printf '%s-%s-%s\n' "${domain}" "${server}" "$((seq + 1))"
}

# Extract "Gtid 1-1-329" / "gtid 1-1-329" from a single error string (not whole SHOW STATUS).
replica_gtid_from_error_text() {
  local err="$1"
  printf '%s\n' "${err}" | sed -n 's/.*[Gg]tid[[:space:]]\{1,\}\([0-9][0-9]*-[0-9][0-9]*-[0-9][0-9]*\).*/\1/p' | head -1
}

# GTID of the *failed SQL event* (the one to mark applied when skipping).
# Never use Gtid_IO_Pos (IO can be far ahead of SQL → jump past master's binlog → 1236).
# Args: status_text [optional live gtid_slave_pos from SELECT @@gtid_slave_pos]
replica_failed_gtid() {
  local status_text="$1"
  local live_slave_pos="${2:-}"
  local from_err err_sql err_any gtid_pos next

  err_sql="$(replica_status_field "${status_text}" "Last_SQL_Error")"
  err_any="$(replica_status_field "${status_text}" "Last_Error")"
  from_err="$(replica_gtid_from_error_text "${err_sql}")"
  [ -z "${from_err}" ] && from_err="$(replica_gtid_from_error_text "${err_any}")"
  if [ -n "${from_err}" ]; then
    printf '%s\n' "${from_err}"
    return 0
  fi

  # Fall back: next after *SQL* cursor (gtid_slave_pos / Executed), never IO position.
  gtid_pos="${live_slave_pos}"
  if [ -z "${gtid_pos}" ]; then
    gtid_pos="$(replica_status_field "${status_text}" "Executed_Gtid_Set")"
  fi
  gtid_pos="$(printf '%s' "${gtid_pos}" | tr ',' ' ' | tr -s ' ' '\n' | grep -E '^[0-9]+-[0-9]+-[0-9]+$' | head -1 || true)"
  if [ -n "${gtid_pos}" ]; then
    next="$(replica_gtid_increment "${gtid_pos}")" || return 1
    printf '%s\n' "${next}"
    return 0
  fi
  return 1
}

replica_errno_skippable() {
  local errno="$1"
  local allow_csv="$2"
  local part
  [ -z "${errno}" ] || [ "${errno}" = "0" ] && return 1
  IFS=',' read -ra _parts <<< "${allow_csv}"
  for part in "${_parts[@]}"; do
    part="$(echo "${part}" | tr -d '[:space:]')"
    [ "${part}" = "${errno}" ] && return 0
  done
  return 1
}

# Fatal replication errors that cannot be fixed by START SLAVE / single skip.
replica_errno_fatal() {
  local errno="$1"
  case "${errno}" in
    1236|1593|1594|1237) return 0 ;;
    *) return 1 ;;
  esac
}

# Decide action: ok | start | skip | reclone | none
# args: status_text max_skips skips_so_far skip_errnos reclone_enabled reclone_after_fails fail_streak [live_gtid_slave_pos]
replica_plan_action() {
  local status_text="$1"
  local max_skips="$2"
  local skips_so_far="$3"
  local skip_errnos="$4"
  local reclone_enabled="$5"
  local reclone_after_fails="$6"
  local fail_streak="$7"
  local live_slave_pos="${8:-}"

  local io sql errno errno_io gtid
  io="$(replica_status_field "${status_text}" "Slave_IO_Running")"
  sql="$(replica_status_field "${status_text}" "Slave_SQL_Running")"
  errno="$(replica_status_field "${status_text}" "Last_Errno")"
  errno_io="$(replica_status_field "${status_text}" "Last_IO_Errno")"
  [ -z "${errno}" ] || [ "${errno}" = "0" ] && errno="$(replica_status_field "${status_text}" "Last_SQL_Errno")"

  if [ -z "${io}" ] && [ -z "${sql}" ]; then
    printf 'none\n'
    return 0
  fi

  if [ "${io}" = "Yes" ] && [ "${sql}" = "Yes" ] && { [ -z "${errno}" ] || [ "${errno}" = "0" ]; }; then
    printf 'ok\n'
    return 0
  fi

  # Binlog position impossible / master gone: only reclone helps.
  if [ "${reclone_enabled}" != "0" ]; then
    if replica_errno_fatal "${errno}" || replica_errno_fatal "${errno_io}"; then
      printf 'reclone\n'
      return 0
    fi
  fi

  if [ "${reclone_enabled}" != "0" ] && [ "${fail_streak}" -ge "${reclone_after_fails}" ]; then
    printf 'reclone\n'
    return 0
  fi

  if [ "${sql}" != "Yes" ] && replica_errno_skippable "${errno}" "${skip_errnos}"; then
    if [ "${skips_so_far}" -ge "${max_skips}" ]; then
      if [ "${reclone_enabled}" != "0" ]; then
        printf 'reclone\n'
      else
        printf 'none\n'
      fi
      return 0
    fi
    gtid="$(replica_failed_gtid "${status_text}" "${live_slave_pos}")" || gtid=""
    if [ -n "${gtid}" ]; then
      printf 'skip %s\n' "${gtid}"
      return 0
    fi
    # Cannot parse GTID to skip: reclone rather than loop START SLAVE on 1032.
    if [ "${reclone_enabled}" != "0" ]; then
      printf 'reclone\n'
      return 0
    fi
  fi

  if [ "${io}" != "Yes" ] || [ "${sql}" != "Yes" ]; then
    printf 'start\n'
    return 0
  fi

  if [ -n "${errno}" ] && [ "${errno}" != "0" ]; then
    printf 'start\n'
    return 0
  fi

  printf 'none\n'
}
