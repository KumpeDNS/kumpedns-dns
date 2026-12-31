#!/usr/bin/env bash
# Unit tests for closing a DNS tracker when DNS Stack is not affected.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
SCRIPT="${ROOT}/.github/scripts/close-linked-tracker.sh"
WORKFLOW="${ROOT}/.github/workflows/close-linked-tracker.yml"
SYNC_WORKFLOW="${ROOT}/.github/workflows/sync-affected-issues.yml"
BACKEND_WORKFLOW="${ROOT}/../backend/.github/workflows/close-linked-dns-tracker.yml"
FRONTEND_WORKFLOW="${ROOT}/../frontend/.github/workflows/close-linked-dns-tracker.yml"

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

assert_not_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*)
      echo "FAIL: ${msg} (unexpected '${needle}')" >&2
      fail=1
      ;;
    *) echo "ok: ${msg}" ;;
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

assert_file "${SCRIPT}" "close tracker script exists"
assert_file "${WORKFLOW}" "close tracker workflow exists"
assert_contains "$(cat "${WORKFLOW}")" "workflow_call:" "backend/frontend can call the close workflow"
assert_contains "$(cat "${SYNC_WORKFLOW}")" "close-linked-tracker.sh" "DNS sync re-evaluates tracker close"
if [ -f "${BACKEND_WORKFLOW}" ]; then
  assert_contains "$(cat "${BACKEND_WORKFLOW}")" "close-linked-tracker.yml" "backend close/reopen calls DNS tracker workflow"
  assert_contains "$(cat "${BACKEND_WORKFLOW}")" "closed, reopened" "backend reacts to close and reopen"
else
  echo "ok: skip backend close caller checks (sibling repo not checked out)"
fi
if [ -f "${FRONTEND_WORKFLOW}" ]; then
  assert_contains "$(cat "${FRONTEND_WORKFLOW}")" "close-linked-tracker.yml" "frontend close/reopen calls DNS tracker workflow"
else
  echo "ok: skip frontend close caller checks (sibling repo not checked out)"
fi

if [ ! -f "${SCRIPT}" ]; then
  echo "close-linked-tracker tests failed" >&2
  exit 1
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT
mock_bin="${tmpdir}/bin"
state="${tmpdir}/state"
mkdir -p "${mock_bin}" "${state}"

cat >"${mock_bin}/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${GH_MOCK_LOG}"

state="${GH_MOCK_STATE}"
cmd="${1:-}"
shift || true

if [ "${cmd}" = "api" ]; then
  method="GET"
  jq_filter=""
  path=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --method) method="$2"; shift 2 ;;
      --jq) jq_filter="$2"; shift 2 ;;
      *) path="$1"; shift ;;
    esac
  done
  emit() {
    local json="$1"
    if [ -n "${jq_filter}" ]; then
      printf '%s' "${json}" | jq -r "${jq_filter}"
    else
      printf '%s\n' "${json}"
    fi
  }
  case "${method} ${path}" in
    "GET repos/KumpeDNS/kumpedns-dns/issues/43")
      emit "$(cat "${state}/dns-issue.json")"
      exit 0
      ;;
    "GET repos/KumpeDNS/kumpedns-dns/issues/43/issue-field-values")
      cat "${state}/dns-fields.json"
      exit 0
      ;;
    "GET repos/KumpeDNS/kumpedns-backend/issues/22")
      emit "$(cat "${state}/backend-issue.json")"
      exit 0
      ;;
  esac
  echo "gh mock: unexpected api ${method} ${path}" >&2
  exit 1
fi

if [ "${cmd}" = "issue" ]; then
  sub="${1:-}"
  shift || true
  case "${sub}" in
    list)
      repo=""
      jq_filter=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --repo) repo="$2"; shift 2 ;;
          --jq) jq_filter="$2"; shift 2 ;;
          *) shift ;;
        esac
      done
      json='[]'
      if [ "${repo}" = "KumpeDNS/kumpedns-backend" ]; then
        json="$(cat "${state}/backend-linked.json")"
      elif [ "${repo}" = "KumpeDNS/kumpedns-frontend" ]; then
        json="$(cat "${state}/frontend-linked.json")"
      fi
      if [ -n "${jq_filter}" ]; then
        printf '%s' "${json}" | jq -r "${jq_filter}"
      else
        printf '%s\n' "${json}"
      fi
      exit 0
      ;;
    close)
      number="$1"
      shift
      repo=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --repo) repo="$2"; shift 2 ;;
          *) shift ;;
        esac
      done
      printf 'close %s#%s\n' "${repo}" "${number}" >>"${state}/close.log"
      exit 0
      ;;
    reopen)
      number="$1"
      shift
      repo=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --repo) repo="$2"; shift 2 ;;
          *) shift ;;
        esac
      done
      printf 'reopen %s#%s\n' "${repo}" "${number}" >>"${state}/close.log"
      exit 0
      ;;
  esac
fi

echo "gh mock: unexpected invocation: ${cmd} $*" >&2
exit 1
EOF
chmod +x "${mock_bin}/gh"

write_dns_issue() {
  local state_name="$1"
  cat >"${state}/dns-issue.json" <<JSON
{"number": 43, "state": "${state_name}", "body": "allow for DNAME records"}
JSON
}

write_dns_fields() {
  local affected="$1"
  cat >"${state}/dns-fields.json" <<JSON
[
  {
    "issue_field_name": "Affected Repos",
    "data_type": "multi_select",
    "value": "${affected}"
  }
]
JSON
}

write_linked() {
  local backend_state="$1"
  local frontend_state="$2"
  cat >"${state}/backend-linked.json" <<JSON
[{"number": 22, "state": "${backend_state}", "url": "https://github.com/KumpeDNS/kumpedns-backend/issues/22", "body": "<!-- synced-from: KumpeDNS/kumpedns-dns#43 -->"}]
JSON
  cat >"${state}/frontend-linked.json" <<JSON
[{"number": 17, "state": "${frontend_state}", "url": "https://github.com/KumpeDNS/kumpedns-frontend/issues/17", "body": "<!-- synced-from: KumpeDNS/kumpedns-dns#43 -->"}]
JSON
}

run_close() {
  : >"${tmpdir}/gh.log"
  : >"${state}/close.log"
  (
    cd "${tmpdir}"
    env \
      PATH="${mock_bin}:${PATH}" \
      GH_MOCK_LOG="${tmpdir}/gh.log" \
      GH_MOCK_STATE="${state}" \
      SOURCE_REPO="KumpeDNS/kumpedns-dns" \
      ISSUE_NUMBER=43 \
      bash "${SCRIPT}"
  )
}

# DNS Stack selected: leave the DNS issue open even if copies are closed.
write_dns_issue open
write_dns_fields "Backend,DNS Stack,Frontend"
write_linked CLOSED CLOSED
if out="$(run_close)"; then
  echo "ok: DNS Stack path succeeds"
else
  echo "FAIL: DNS Stack path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "${out}" "includes DNS Stack" "does not auto-close when DNS Stack is affected"
assert_eq "$(cat "${state}/close.log")" "" "leaves DNS issue open when DNS Stack is selected"

# DNS Stack not selected, but a linked issue is still open.
write_dns_issue open
write_dns_fields "Backend,Frontend"
write_linked CLOSED OPEN
if out="$(run_close)"; then
  echo "ok: partial close path succeeds"
else
  echo "FAIL: partial close path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "${out}" "still has open linked issue" "waits until every linked issue is closed"
assert_eq "$(cat "${state}/close.log")" "" "does not close DNS while a linked issue is open"

# DNS Stack not selected and every linked issue is closed.
write_dns_issue open
write_dns_fields "Backend,Frontend"
write_linked CLOSED CLOSED
if out="$(run_close)"; then
  echo "ok: full close path succeeds"
else
  echo "FAIL: full close path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "$(cat "${state}/close.log")" "close KumpeDNS/kumpedns-dns#43" "closes DNS tracker when all linked issues are closed"

# Reopen the DNS tracker if a linked issue is opened again.
write_dns_issue closed
write_dns_fields "Backend,Frontend"
write_linked OPEN CLOSED
if out="$(run_close)"; then
  echo "ok: reopen path succeeds"
else
  echo "FAIL: reopen path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "$(cat "${state}/close.log")" "reopen KumpeDNS/kumpedns-dns#43" "reopens DNS tracker when a linked issue reopens"

# Closing a backend copy resolves the DNS issue from the synced-from marker.
write_dns_issue open
write_dns_fields "Backend"
cat >"${state}/backend-issue.json" <<'JSON'
{"number": 22, "body": "<!-- synced-from: KumpeDNS/kumpedns-dns#43 -->"}
JSON
cat >"${state}/backend-linked.json" <<'JSON'
[{"number": 22, "state": "CLOSED", "url": "https://github.com/KumpeDNS/kumpedns-backend/issues/22", "body": "<!-- synced-from: KumpeDNS/kumpedns-dns#43 -->"}]
JSON
echo '[]' >"${state}/frontend-linked.json"
: >"${state}/close.log"
if out="$(
  cd "${tmpdir}"
  env \
    PATH="${mock_bin}:${PATH}" \
    GH_MOCK_LOG="${tmpdir}/gh.log" \
    GH_MOCK_STATE="${state}" \
    SOURCE_REPO="KumpeDNS/kumpedns-dns" \
    LINKED_REPO="KumpeDNS/kumpedns-backend" \
    LINKED_ISSUE_NUMBER=22 \
    bash "${SCRIPT}"
)"; then
  echo "ok: linked close path succeeds"
else
  echo "FAIL: linked close path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "$(cat "${state}/close.log")" "close KumpeDNS/kumpedns-dns#43" "closes DNS tracker from a linked backend close"

if [ "${fail}" -ne 0 ]; then
  echo "close-linked-tracker tests failed" >&2
  exit 1
fi
echo "All close-linked-tracker tests passed."
