#!/usr/bin/env bash
# Unit tests for parse-affected-repos.sh
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=../.github/scripts/parse-affected-repos.sh
. "${ROOT}/.github/scripts/parse-affected-repos.sh"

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

# Issue-form multi-select renders as comma-separated under the heading.
body_form="$(
  cat <<'EOF'
### Summary

Broken AXFR

### Affected Repos

Backend, Frontend

### Environment

prod
EOF
)"
assert_eq "$(parse_affected_repos "${body_form}")" "Backend Frontend" "form dropdown Backend+Frontend"

body_dns_only="$(
  cat <<'EOF'
### Affected Repos

DNS
EOF
)"
assert_eq "$(parse_affected_repos "${body_dns_only}")" "" "DNS-only yields no remote targets"

body_backend="$(
  cat <<'EOF'
### Affected Repos

Backend
EOF
)"
assert_eq "$(parse_affected_repos "${body_backend}")" "Backend" "Backend only"

body_checks="$(
  cat <<'EOF'
### Affected Repos

- [x] Backend
- [ ] Frontend
- [x] DNS
EOF
)"
assert_eq "$(parse_affected_repos "${body_checks}")" "Backend" "checkbox Backend checked"

body_freeform="$(
  cat <<'EOF'
Something broke.

Affected Repos: Frontend, Backend
EOF
)"
assert_eq "$(parse_affected_repos "${body_freeform}")" "Backend Frontend" "freeform line sorted unique"

body_none="$(
  cat <<'EOF'
### Summary

No field here
EOF
)"
assert_eq "$(parse_affected_repos "${body_none}")" "" "missing field → empty"

# Issue #43 stores Affected Repos as a sidebar multi-select, not in the body.
assert_eq "$(parse_affected_repos "allow for DNAME records")" "" "plain body without field → empty"
assert_eq "$(parse_affected_repo_selection "Backend,DNS Stack,Frontend")" "Backend Frontend" "issue field multi-select value"
assert_eq "$(parse_affected_repo_selection "DNS Stack")" "" "DNS Stack field-only yields no remote targets"
assert_eq "$(parse_affected_repo_selection "Frontend")" "Frontend" "issue field Frontend only"

if selection_includes_dns_stack "Backend,DNS Stack,Frontend"; then
  echo "ok: field with DNS Stack is detected"
else
  echo "FAIL: field with DNS Stack is detected" >&2
  fail=1
fi
if selection_includes_dns_stack "Backend,Frontend"; then
  echo "FAIL: field without DNS Stack is not treated as DNS" >&2
  fail=1
else
  echo "ok: field without DNS Stack is not treated as DNS"
fi
if body_includes_dns_stack "${body_checks}"; then
  echo "ok: checked DNS body box is detected"
else
  echo "FAIL: checked DNS body box is detected" >&2
  fail=1
fi
if body_includes_dns_stack "${body_backend}"; then
  echo "FAIL: Backend-only body is not treated as DNS" >&2
  fail=1
else
  echo "ok: Backend-only body is not treated as DNS"
fi

assert_eq "$(affected_repo_slug Backend)" "KumpeDNS/kumpedns-backend" "Backend slug"
assert_eq "$(affected_repo_slug Frontend)" "KumpeDNS/kumpedns-frontend" "Frontend slug"
assert_eq "$(affected_repo_slug DNS)" "" "DNS has no remote slug"
assert_eq "$(affected_repo_slug "DNS Stack")" "" "DNS Stack has no remote slug"
assert_eq "$(affected_repo_slug Other)" "" "unknown → empty"

if [ "${fail}" -ne 0 ]; then
  echo "parse-affected-repos tests failed" >&2
  exit 1
fi
echo "All parse-affected-repos tests passed."
