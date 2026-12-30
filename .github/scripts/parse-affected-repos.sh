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
