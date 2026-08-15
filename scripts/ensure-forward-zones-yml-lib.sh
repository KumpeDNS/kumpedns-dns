#!/usr/bin/env sh
# Ensure Recursor 5.x YAML forward_zones_file exists.
# Migrates legacy zone=target lines from private-forward-zones.list when needed.
# Usage (execute): ensure-forward-zones-yml-lib.sh [routing-dir]
# Usage (source):  . ensure-forward-zones-yml-lib.sh && ensure_forward_zones_yml <dir>
# Busybox ash compatible (no nested functions).

_kfw_list_has_zones() {
  [ -f "$1" ] || return 1
  grep -q '^[^#[:space:]][^=]*=.' "$1" 2>/dev/null
}

_kfw_yml_has_zones() {
  [ -f "$1" ] || return 1
  grep -q '^[[:space:]]*-[[:space:]]*zone:' "$1" 2>/dev/null
}

_kfw_convert_list_to_yml() {
  _src="$1"
  _dst="$2"
  _tmp="${_dst}.tmp.$$"
  {
    echo "# Migrated by ensure_forward_zones_yml from private-forward-zones.list"
    _any=0
    while IFS= read -r _line || [ -n "${_line}" ]; do
      case "${_line}" in
        ''|\#*) continue ;;
      esac
      case "${_line}" in
        *=*)
          _zone="${_line%%=*}"
          _target="${_line#*=}"
          _zone=$(printf '%s' "${_zone}" | tr -d '[:space:]')
          _target=$(printf '%s' "${_target}" | tr -d '[:space:]')
          [ -n "${_zone}" ] && [ -n "${_target}" ] || continue
          echo "- zone: ${_zone}"
          echo "  forwarders:"
          echo "    - ${_target}"
          _any=1
          ;;
      esac
    done < "${_src}"
    if [ "${_any}" -eq 0 ]; then
      echo "[]"
    fi
  } > "${_tmp}"
  mv "${_tmp}" "${_dst}"
}

ensure_forward_zones_yml() {
  _dir="${1:-/var/lib/kumpedns/routing}"
  _yml="${_dir}/private-forward-zones.yml"
  _list="${_dir}/private-forward-zones.list"

  mkdir -p "${_dir}" 2>/dev/null || true

  # Primary mounts this volume :ro (backend/routing-init write). Never fail startup.
  if [ ! -d "${_dir}" ]; then
    echo "ensure_forward_zones_yml: ${_dir} missing; skip" >&2
    return 0
  fi
  if [ ! -w "${_dir}" ]; then
    echo "ensure_forward_zones_yml: ${_dir} not writable (read-only mount); skip" >&2
    return 0
  fi

  if _kfw_yml_has_zones "${_yml}"; then
    return 0
  fi

  if _kfw_list_has_zones "${_list}"; then
    if ! _kfw_convert_list_to_yml "${_list}" "${_yml}"; then
      echo "ensure_forward_zones_yml: migrate failed; skip" >&2
      return 0
    fi
    echo "ensure_forward_zones_yml: migrated ${_list} -> ${_yml}"
    return 0
  fi

  if [ ! -f "${_yml}" ]; then
    if printf '%s\n' '[]' > "${_yml}" 2>/dev/null; then
      echo "ensure_forward_zones_yml: created empty ${_yml}"
    else
      echo "ensure_forward_zones_yml: could not create ${_yml}; skip" >&2
    fi
  fi
  return 0
}

case "${0##*/}" in
  ensure-forward-zones-yml-lib.sh|ensure-forward-zones-yml.sh)
    ensure_forward_zones_yml "${1:-/var/lib/kumpedns/routing}"
    ;;
esac
