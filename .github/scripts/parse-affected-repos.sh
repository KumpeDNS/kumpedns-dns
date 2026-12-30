#!/usr/bin/env bash
# Parse "Affected Repos" from a GitHub issue body (issue form or freeform)
# or from the sidebar multi-select issue field.
# Sourced by sync workflow + unit tests. Safe to source (no main side effects).

# Map UI labels → remote slugs. DNS / DNS Stack is the source repo (no copy).
affected_repo_slug() {
  case "$1" in
    Backend | backend) echo "KumpeDNS/kumpedns-backend" ;;
    Frontend | frontend) echo "KumpeDNS/kumpedns-frontend" ;;
    DNS | dns | "DNS Stack" | "dns stack") echo "" ;;
    *) echo "" ;;
  esac
}

token_is_dns_stack() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    dns | "dns stack") return 0 ;;
    *) return 1 ;;
  esac
}

# True when a comma-separated Affected Repos field includes DNS / DNS Stack.
selection_includes_dns_stack() {
  local text="$1"
  local token

  [ -n "${text}" ] || return 1

  while IFS= read -r token || [ -n "${token}" ]; do
    token="$(printf '%s' "${token}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -n "${token}" ] || continue
    if token_is_dns_stack "${token}"; then
      return 0
    fi
  done < <(printf '%s\n' "${text}" | tr ',' '\n')

  return 1
}

affected_repos_section() {
  local body="$1"

  if printf '%s\n' "${body}" | grep -qiE '^###[[:space:]]*Affected Repos[[:space:]]*$'; then
    printf '%s\n' "${body}" | awk '
      BEGIN { IGNORECASE=1 }
      /^###[[:space:]]*Affected Repos[[:space:]]*$/ { grab=1; next }
      /^###[[:space:]]/ { if (grab) exit }
      grab { print }
    '
  else
    printf '%s\n' "${body}" | grep -iE '^Affected Repos[[:space:]]*:' | head -1 | sed -E 's/^[Aa]ffected [Rr]epos[[:space:]]*:[[:space:]]*//'
  fi
}

# True when the issue body Affected Repos section includes DNS / DNS Stack.
body_includes_dns_stack() {
  local body="$1"
  local section="" line token

  section="$(affected_repos_section "${body}")"
  [ -n "${section}" ] || return 1

  while IFS= read -r line || [ -n "${line}" ]; do
    line="$(printf '%s' "${line}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -n "${line}" ] || continue

    if printf '%s' "${line}" | grep -qiE '^\-[[:space:]]*\[[Xx]\].*'; then
      token="$(printf '%s' "${line}" | sed -E 's/^\-[[:space:]]*\[[Xx]\][[:space:]]*//I')"
      token="$(printf '%s' "${token}" | sed -E 's/[[:space:]]+$//')"
      if token_is_dns_stack "${token}" || token_is_dns_stack "$(printf '%s' "${token}" | awk '{print $1}')"; then
        return 0
      fi
      continue
    fi
    if printf '%s' "${line}" | grep -qiE '^\-[[:space:]]*\[[[:space:]]*\].*'; then
      continue
    fi

    if selection_includes_dns_stack "${line}"; then
      return 0
    fi
    # shellcheck disable=SC2086
    for token in $(printf '%s' "${line}" | tr ',/' '  '); do
      if token_is_dns_stack "${token}"; then
        return 0
      fi
    done
  done <<<"${section}"

  return 1
}

# Prefer the sidebar field; fall back to the issue body.
affected_repos_include_dns_stack() {
  local field="$1"
  local body="$2"

  if [ -n "${field}" ]; then
    selection_includes_dns_stack "${field}"
    return $?
  fi
  body_includes_dns_stack "${body}"
}

# Parse a comma-separated Affected Repos value such as "Backend,DNS Stack,Frontend".
# stdout: space-separated unique labels among Backend Frontend (never DNS), sorted.
parse_affected_repo_selection() {
  local text="$1"
  local token
  local -a found=()

  [ -n "${text}" ] || {
    echo ""
    return 0
  }

  while IFS= read -r token || [ -n "${token}" ]; do
    token="$(printf '%s' "${token}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -n "${token}" ] || continue
    case "$(printf '%s' "${token}" | tr '[:upper:]' '[:lower:]')" in
      backend) found+=("Backend") ;;
      frontend) found+=("Frontend") ;;
    esac
  done < <(printf '%s\n' "${text}" | tr ',' '\n')

  if [ "${#found[@]}" -eq 0 ]; then
    echo ""
    return 0
  fi

  printf '%s\n' "${found[@]}" | sort -u | tr '\n' ' ' | sed -E 's/[[:space:]]+$//'
  echo
}

# stdout: space-separated unique labels among Backend Frontend (never DNS), sorted.
parse_affected_repos() {
  local body="$1"
  local section="" line token
  local -a found=()

  # Prefer ### Affected Repos section (GitHub Issue Forms).
  if printf '%s\n' "${body}" | grep -qiE '^###[[:space:]]*Affected Repos[[:space:]]*$'; then
    section="$(
      printf '%s\n' "${body}" | awk '
        BEGIN { IGNORECASE=1 }
        /^###[[:space:]]*Affected Repos[[:space:]]*$/ { grab=1; next }
        /^###[[:space:]]/ { if (grab) exit }
        grab { print }
      '
    )"
  else
    # Freeform: "Affected Repos: Backend, Frontend"
    section="$(
      printf '%s\n' "${body}" | grep -iE '^Affected Repos[[:space:]]*:' | head -1 | sed -E 's/^[Aa]ffected [Rr]epos[[:space:]]*:[[:space:]]*//'
    )"
  fi

  [ -n "${section}" ] || {
    echo ""
    return 0
  }

  while IFS= read -r line || [ -n "${line}" ]; do
    line="$(printf '%s' "${line}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -n "${line}" ] || continue

    # Checkbox lines: - [x] Backend
    if printf '%s' "${line}" | grep -qiE '^\-[[:space:]]*\[[Xx]\].*'; then
      token="$(printf '%s' "${line}" | sed -E 's/^\-[[:space:]]*\[[Xx]\][[:space:]]*//I')"
      token="$(printf '%s' "${token}" | sed -E 's/[^A-Za-z].*$//; s/[[:space:]]+$//')"
      case "$(printf '%s' "${token}" | tr '[:upper:]' '[:lower:]')" in
        backend) found+=("Backend") ;;
        frontend) found+=("Frontend") ;;
      esac
      continue
    fi
    # Unchecked checkbox — skip
    if printf '%s' "${line}" | grep -qiE '^\-[[:space:]]*\[[[:space:]]*\].*'; then
      continue
    fi

    # Comma / whitespace separated tokens on a line
    # shellcheck disable=SC2086
    for token in $(printf '%s' "${line}" | tr ',/' '  '); do
      token="$(printf '%s' "${token}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[^A-Za-z].*$//')"
      case "$(printf '%s' "${token}" | tr '[:upper:]' '[:lower:]')" in
        backend) found+=("Backend") ;;
        frontend) found+=("Frontend") ;;
      esac
    done
  done <<<"${section}"

  if [ "${#found[@]}" -eq 0 ]; then
    echo ""
    return 0
  fi

  # Unique + sort
  printf '%s\n' "${found[@]}" | sort -u | tr '\n' ' ' | sed -E 's/[[:space:]]+$//'
  echo
}
