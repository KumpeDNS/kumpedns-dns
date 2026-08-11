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

assert_eq "$(affected_repo_slug Backend)" "KumpeDNS/kumpedns-backend" "Backend slug"
assert_eq "$(affected_repo_slug Frontend)" "KumpeDNS/kumpedns-frontend" "Frontend slug"
assert_eq "$(affected_repo_slug DNS)" "" "DNS has no remote slug"
assert_eq "$(affected_repo_slug Other)" "" "unknown → empty"

if [ "${fail}" -ne 0 ]; then
  echo "parse-affected-repos tests failed" >&2
  exit 1
fi
echo "All parse-affected-repos tests passed."
