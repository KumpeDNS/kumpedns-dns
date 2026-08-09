#!/bin/sh
# Pure helpers for secondary-edge-sync.sh (sourced by the sync loop + unit tests).
# shellcheck shell=sh

lua_escape() {
  # shellcheck disable=SC2001
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

owner_fqdn() {
  # $1 record_name $2 zone_name — absolute lowercase name with trailing dot
  rec="$1"
  zone="$2"
  case "${zone}" in
    *.) ;;
    *) zone="${zone}." ;;
  esac
  zone=$(printf '%s' "${zone}" | tr '[:upper:]' '[:lower:]')
  case "${rec}" in
    @|"")
      printf '%s' "${zone}"
      return
      ;;
  esac
  rec=$(printf '%s' "${rec}" | tr '[:upper:]' '[:lower:]')
  case "${rec}" in
    *.)
      printf '%s' "${rec}"
      return
      ;;
  esac
  bare="${zone%.}"
  case "${rec}" in
    "${bare}"|*.${bare})
      printf '%s.' "${rec%.}"
      return
      ;;
  esac
  printf '%s.%s' "${rec}" "${zone}"
}

# Emit one dnsdist SpoofAction line for A/AAAA/CNAME (empty on unsupported type).
render_spoof_action_line() {
  # $1 zone $2 record_name $3 record_type $4 cidr $5 rdata
  zone="$1"
  rname="$2"
  rtype=$(printf '%s' "$3" | tr '[:lower:]' '[:upper:]')
  cidr="$4"
  rdata="$5"
  case "${rtype}" in
    A|AAAA|CNAME) ;;
    *)
      return 0
      ;;
  esac
  [ -n "${cidr}" ] && [ -n "${rdata}" ] || return 0
  qname=$(owner_fqdn "${rname}" "${zone}")
  ecidr=$(lua_escape "${cidr}")
  eqname=$(lua_escape "${qname}")
  erdata=$(lua_escape "${rdata}")
  if [ "${rtype}" = "CNAME" ]; then
    case "${erdata}" in
      *.) ct="${erdata}" ;;
      *) ct="${erdata}." ;;
    esac
    ct=$(printf '%s' "${ct}" | tr '[:upper:]' '[:lower:]')
    action="SpoofCNAMEAction(\"${ct}\")"
  else
    action="SpoofAction(\"${erdata}\")"
  fi
  printf 'addAction(AndRule{makeRule("%s"), QNameRule("%s"), QTypeRule(DNSQType.%s)}, %s)\n' \
    "${ecidr}" "${eqname}" "${rtype}" "${action}"
}

core_hash_from_file() {
  # Ignore generation stamp so unchanged rule sets do not thrash dnsdist.
  grep -v '^-- generation=' "$1" | cksum | awk '{print $1}'
}
