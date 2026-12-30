#!/usr/bin/env bash
# Unit tests for manual sync of a specific open DNS issue.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
WORKFLOW="${ROOT}/.github/workflows/sync-affected-issues.yml"
SCRIPT="${ROOT}/.github/scripts/write-sync-issue-payload.sh"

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

assert_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*) echo "ok: ${msg}" ;;
    *)
      echo "FAIL: ${msg} (missing '${needle}')" >&2
      fail=1
      ;;
  esac
}

assert_file() {
  local path="$1" msg="$2"
  if [ -f "${path}" ]; then
    echo "ok: ${msg}"
  else
    echo "FAIL: ${msg} (missing ${path})" >&2
    fail=1
  fi
}

workflow="$(cat "${WORKFLOW}")"
assert_contains "${workflow}" "workflow_dispatch:" "workflow can be started manually"
assert_contains "${workflow}" "issue_number:" "manual run requires an issue number input"
assert_contains "${workflow}" "inputs.issue_number" "concurrency/input wiring uses the chosen issue"
assert_contains "${workflow}" "write-sync-issue-payload.sh" "workflow writes payload via the resolve script"

assert_file "${SCRIPT}" "resolve script exists"

if [ ! -f "${SCRIPT}" ]; then
  echo "sync-affected-issues dispatch tests failed" >&2
  exit 1
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT
mock_bin="${tmpdir}/bin"
mkdir -p "${mock_bin}"
cat >"${mock_bin}/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${GH_MOCK_LOG}"
if [ "${1:-}" = "api" ]; then
  if [ ! -f "${GH_MOCK_JSON}" ]; then
    echo "gh mock: issue not found" >&2
    exit 1
  fi
  cat "${GH_MOCK_JSON}"
  exit 0
fi
echo "gh mock: unexpected invocation: $*" >&2
exit 1
EOF
chmod +x "${mock_bin}/gh"

run_payload() {
  local outdir="$1"
  shift
  mkdir -p "${outdir}"
  (
    cd "${outdir}"
    env \
      PATH="${mock_bin}:${PATH}" \
      GH_MOCK_LOG="${tmpdir}/gh.log" \
      SOURCE_REPO="KumpeDNS/kumpedns-dns" \
      EVENT_NAME="workflow_dispatch" \
      "$@" \
      bash "${SCRIPT}"
  )
}

open_json="${tmpdir}/open.json"
cat >"${open_json}" <<'EOF'
{
  "number": 42,
  "title": "AXFR broken",
  "body": "### Affected Repos\n\nBackend",
  "html_url": "https://github.com/KumpeDNS/kumpedns-dns/issues/42",
  "state": "open"
}
EOF

closed_json="${tmpdir}/closed.json"
cat >"${closed_json}" <<'EOF'
{
  "number": 7,
  "title": "Already done",
  "body": "### Affected Repos\n\nFrontend",
  "html_url": "https://github.com/KumpeDNS/kumpedns-dns/issues/7",
  "state": "closed"
}
EOF

pr_json="${tmpdir}/pr.json"
cat >"${pr_json}" <<'EOF'
{
  "number": 9,
  "title": "A pull request",
  "body": "not an issue",
  "html_url": "https://github.com/KumpeDNS/kumpedns-dns/pull/9",
  "state": "open",
  "pull_request": {"url": "https://api.github.com/repos/KumpeDNS/kumpedns-dns/pulls/9"}
}
EOF

# Manual run on a specific open issue writes the same payload files as the event path.
open_out="${tmpdir}/open-out"
: >"${tmpdir}/gh.log"
if run_payload "${open_out}" GH_MOCK_JSON="${open_json}" ISSUE_NUMBER=42; then
  echo "ok: open issue payload succeeds"
else
  echo "FAIL: open issue payload succeeds" >&2
  fail=1
fi
assert_eq "$(cat "${open_out}/issue-number.txt" 2>/dev/null || true)" "42" "writes issue number"
assert_eq "$(cat "${open_out}/issue-title.txt" 2>/dev/null || true)" "AXFR broken" "writes issue title"
assert_eq "$(cat "${open_out}/issue-url.txt" 2>/dev/null || true)" "https://github.com/KumpeDNS/kumpedns-dns/issues/42" "writes issue url"
assert_contains "$(cat "${open_out}/issue-body.md" 2>/dev/null || true)" "Backend" "writes issue body"
assert_contains "$(cat "${tmpdir}/gh.log")" "repos/KumpeDNS/kumpedns-dns/issues/42" "fetches the requested issue"

# Closed issues are rejected for a manual run.
closed_out="${tmpdir}/closed-out"
if run_payload "${closed_out}" GH_MOCK_JSON="${closed_json}" ISSUE_NUMBER=7; then
  echo "FAIL: closed issue is rejected" >&2
  fail=1
else
  echo "ok: closed issue is rejected"
fi

# Pull requests are rejected.
pr_out="${tmpdir}/pr-out"
if run_payload "${pr_out}" GH_MOCK_JSON="${pr_json}" ISSUE_NUMBER=9; then
  echo "FAIL: pull request is rejected" >&2
  fail=1
else
  echo "ok: pull request is rejected"
fi

# Missing / invalid issue numbers fail before calling GitHub.
missing_out="${tmpdir}/missing-out"
if run_payload "${missing_out}" GH_MOCK_JSON="${open_json}"; then
  echo "FAIL: missing issue number is rejected" >&2
  fail=1
else
  echo "ok: missing issue number is rejected"
fi

invalid_out="${tmpdir}/invalid-out"
if run_payload "${invalid_out}" GH_MOCK_JSON="${open_json}" ISSUE_NUMBER=abc; then
  echo "FAIL: non-numeric issue number is rejected" >&2
  fail=1
else
  echo "ok: non-numeric issue number is rejected"
fi

# Issues-event path still uses the webhook payload and does not require an open-state check.
event_out="${tmpdir}/event-out"
mkdir -p "${event_out}"
if (
  cd "${event_out}"
  PATH="${mock_bin}:${PATH}" \
    GH_MOCK_LOG="${tmpdir}/gh-event.log" \
    GH_MOCK_JSON="${closed_json}" \
    SOURCE_REPO="KumpeDNS/kumpedns-dns" \
    EVENT_NAME="issues" \
    ISSUE_NUMBER=7 \
    ISSUE_TITLE="Already done" \
    ISSUE_BODY="### Affected Repos"$'\n\n'"Frontend" \
    ISSUE_URL="https://github.com/KumpeDNS/kumpedns-dns/issues/7" \
    bash "${SCRIPT}"
); then
  echo "ok: issues event uses provided payload"
else
  echo "FAIL: issues event uses provided payload" >&2
  fail=1
fi
assert_eq "$(cat "${event_out}/issue-number.txt" 2>/dev/null || true)" "7" "event path writes issue number"
assert_eq "$(cat "${event_out}/issue-title.txt" 2>/dev/null || true)" "Already done" "event path writes issue title"

if [ "${fail}" -ne 0 ]; then
  echo "sync-affected-issues dispatch tests failed" >&2
  exit 1
fi
echo "All sync-affected-issues dispatch tests passed."
