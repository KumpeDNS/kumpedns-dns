#!/usr/bin/env bash
# Unit tests for syncing assignees, fields, and issue type from a linked Backend/Frontend issue.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
SCRIPT="${ROOT}/.github/scripts/sync-from-linked-issue.sh"
WORKFLOW="${ROOT}/.github/workflows/sync-from-linked-issue.yml"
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

assert_file "${SCRIPT}" "reverse sync script exists"
assert_file "${WORKFLOW}" "reverse sync workflow exists"
assert_contains "$(cat "${WORKFLOW}")" "workflow_call:" "DNS repo exposes a callable reverse-sync workflow"
assert_contains "$(cat "${WORKFLOW}")" "issue type" "reverse sync workflow documents issue type"
if [ -f "${BACKEND_WORKFLOW}" ]; then
  assert_contains "$(cat "${BACKEND_WORKFLOW}")" "sync-from-linked-issue.yml" "backend calls reverse sync"
  assert_contains "$(cat "${BACKEND_WORKFLOW}")" "assigned, unassigned, field_added, field_removed" "backend reruns on assignee and field changes"
  assert_contains "$(cat "${BACKEND_WORKFLOW}")" "typed, untyped" "backend reruns on issue type changes"
else
  echo "ok: skip backend reverse-sync caller checks (sibling repo not checked out)"
fi
if [ -f "${FRONTEND_WORKFLOW}" ]; then
  assert_contains "$(cat "${FRONTEND_WORKFLOW}")" "sync-from-linked-issue.yml" "frontend calls reverse sync"
  assert_contains "$(cat "${FRONTEND_WORKFLOW}")" "assigned, unassigned, field_added, field_removed" "frontend reruns on assignee and field changes"
  assert_contains "$(cat "${FRONTEND_WORKFLOW}")" "typed, untyped" "frontend reruns on issue type changes"
else
  echo "ok: skip frontend reverse-sync caller checks (sibling repo not checked out)"
fi

if [ ! -f "${SCRIPT}" ]; then
  echo "sync-from-linked-issue tests failed" >&2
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
  input=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --method) method="$2"; shift 2 ;;
      --jq) jq_filter="$2"; shift 2 ;;
      --input)
        if [ "$2" = "-" ]; then input="$(cat)"; else input="$(cat "$2")"; fi
        shift 2
        ;;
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
    "GET repos/KumpeDNS/kumpedns-backend/issues/22")
      emit "$(cat "${state}/backend-issue.json")"
      exit 0
      ;;
    "GET repos/KumpeDNS/kumpedns-backend/issues/22/issue-field-values")
      cat "${state}/backend-fields.json"
      exit 0
      ;;
    "GET repos/KumpeDNS/kumpedns-dns/issues/43")
      emit "$(cat "${state}/dns-issue.json")"
      exit 0
      ;;
    "GET repos/KumpeDNS/kumpedns-dns/issues/43/issue-field-values")
      cat "${state}/dns-fields.json"
      exit 0
      ;;
    "GET repos/KumpeDNS/kumpedns-frontend/issues/17")
      emit "$(cat "${state}/frontend-issue.json")"
      exit 0
      ;;
    "GET repos/KumpeDNS/kumpedns-frontend/issues/17/issue-field-values")
      cat "${state}/frontend-fields.json"
      exit 0
      ;;
    "POST repos/KumpeDNS/kumpedns-dns/issues/43/issue-field-values")
      printf '%s\n' "${input}" >"${state}/dns-fields-post.json"
      printf '%s\n' "${input}"
      exit 0
      ;;
    "POST repos/KumpeDNS/kumpedns-frontend/issues/17/issue-field-values")
      printf '%s\n' "${input}" >"${state}/frontend-fields-post.json"
      printf '%s\n' "${input}"
      exit 0
      ;;
    DELETE\ repos/KumpeDNS/kumpedns-dns/issues/43/issue-field-values/*)
      printf '%s\n' "${path}" >>"${state}/dns-fields-delete.log"
      exit 0
      ;;
    DELETE\ repos/KumpeDNS/kumpedns-frontend/issues/17/issue-field-values/*)
      printf '%s\n' "${path}" >>"${state}/frontend-fields-delete.log"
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
      if [ "${repo}" = "KumpeDNS/kumpedns-frontend" ] && [ -f "${state}/frontend-linked.json" ]; then
        json="$(cat "${state}/frontend-linked.json")"
      fi
      if [ -n "${jq_filter}" ]; then
        printf '%s' "${json}" | jq -r "${jq_filter}"
      else
        printf '%s\n' "${json}"
      fi
      exit 0
      ;;
    edit)
      number="$1"
      shift
      repo=""
      action=""
      login=""
      type_name=""
      remove_type=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --repo) repo="$2"; shift 2 ;;
          --add-assignee) action="add"; login="$2"; shift 2 ;;
          --remove-assignee) action="remove"; login="$2"; shift 2 ;;
          --type) type_name="$2"; shift 2 ;;
          --remove-type) remove_type=1; shift ;;
          *) shift ;;
        esac
      done
      if [ -n "${action}" ]; then
        printf '%s %s %s\n' "${action}" "${login}" "${repo}#${number}" >>"${state}/assignee-edits.log"
      fi
      if [ -n "${type_name}" ]; then
        printf 'set %s %s#%s\n' "${type_name}" "${repo}" "${number}" >>"${state}/type-edits.log"
      fi
      if [ "${remove_type}" = "1" ]; then
        printf 'remove %s#%s\n' "${repo}" "${number}" >>"${state}/type-edits.log"
      fi
      exit 0
      ;;
  esac
fi

echo "gh mock: unexpected invocation: ${cmd} $*" >&2
exit 1
EOF
chmod +x "${mock_bin}/gh"

write_linked_backend() {
  cat >"${state}/backend-issue.json" <<'JSON'
{
  "number": 22,
  "body": "<!-- synced-from: KumpeDNS/kumpedns-dns#43 -->\n\nCopied from DNS.",
  "assignees": [{"login": "backenddev"}],
  "type": {"name": "Feature"}
}
JSON
  cat >"${state}/backend-fields.json" <<'JSON'
[
  {
    "issue_field_id": 45402402,
    "data_type": "multi_select",
    "issue_field_name": "Affected Repos",
    "value": "Backend,Frontend",
    "multi_select_options": [
      {"id": 79466201, "name": "Backend"},
      {"id": 79466202, "name": "Frontend"}
    ]
  },
  {
    "issue_field_id": 43765427,
    "data_type": "single_select",
    "issue_field_name": "Priority",
    "single_select_option": {"id": 76592643, "name": "Urgent"}
  },
  {
    "issue_field_id": 43765430,
    "data_type": "single_select",
    "issue_field_name": "Effort",
    "single_select_option": {"id": 76592647, "name": "High"}
  }
]
JSON
}

write_stale_dns_and_frontend() {
  cat >"${state}/dns-issue.json" <<'JSON'
{"number": 43, "assignees": [{"login": "justinkumpe"}], "type": {"name": "Bug"}}
JSON
  cat >"${state}/dns-fields.json" <<'JSON'
[
  {
    "issue_field_id": 43765427,
    "data_type": "single_select",
    "issue_field_name": "Priority",
    "single_select_option": {"id": 76592644, "name": "High"}
  }
]
JSON
  cat >"${state}/frontend-linked.json" <<'JSON'
[{"number": 17, "body": "<!-- synced-from: KumpeDNS/kumpedns-dns#43 -->"}]
JSON
  cat >"${state}/frontend-issue.json" <<'JSON'
{"number": 17, "assignees": [], "type": {"name": "Bug"}}
JSON
  echo '[]' >"${state}/frontend-fields.json"
}

run_reverse() {
  : >"${tmpdir}/gh.log"
  : >"${state}/assignee-edits.log"
  : >"${state}/type-edits.log"
  : >"${state}/dns-fields-delete.log"
  : >"${state}/frontend-fields-delete.log"
  rm -f "${state}/dns-fields-post.json" "${state}/frontend-fields-post.json"
  (
    cd "${tmpdir}"
    env \
      PATH="${mock_bin}:${PATH}" \
      GH_MOCK_LOG="${tmpdir}/gh.log" \
      GH_MOCK_STATE="${state}" \
      SOURCE_REPO="KumpeDNS/kumpedns-dns" \
      LINKED_REPO="KumpeDNS/kumpedns-backend" \
      LINKED_ISSUE_NUMBER=22 \
      bash "${SCRIPT}"
  )
}

write_linked_backend
write_stale_dns_and_frontend

if out="$(run_reverse)"; then
  echo "ok: reverse sync succeeds"
else
  echo "FAIL: reverse sync succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "${out}" "KumpeDNS/kumpedns-dns#43" "finds the DNS tracker from the synced-from marker"
assert_contains "$(cat "${state}/assignee-edits.log")" "add backenddev KumpeDNS/kumpedns-dns#43" "copies linked assignee onto DNS"
assert_contains "$(cat "${state}/assignee-edits.log")" "remove justinkumpe KumpeDNS/kumpedns-dns#43" "removes DNS assignee not on the linked issue"
assert_contains "$(cat "${state}/assignee-edits.log")" "add backenddev KumpeDNS/kumpedns-frontend#17" "copies linked assignee onto the sibling issue"
assert_contains "$(cat "${state}/type-edits.log")" "set Feature KumpeDNS/kumpedns-dns#43" "copies linked issue type back to DNS"
assert_contains "$(cat "${state}/type-edits.log")" "set Feature KumpeDNS/kumpedns-frontend#17" "copies linked issue type onto the sibling issue"
dns_post="$(cat "${state}/dns-fields-post.json" 2>/dev/null || true)"
assert_contains "${dns_post}" '"value":"Urgent"' "copies Priority back to DNS"
assert_contains "${dns_post}" '"value":"High"' "copies Effort back to DNS"
assert_contains "${dns_post}" '"field_id":45402402' "copies Affected Repos back to DNS"
assert_contains "${dns_post}" '"Backend"' "copies Affected Repos Backend back to DNS"
assert_contains "${dns_post}" '"Frontend"' "copies Affected Repos Frontend back to DNS"
frontend_post="$(cat "${state}/frontend-fields-post.json" 2>/dev/null || true)"
assert_contains "${frontend_post}" '"value":"Urgent"' "copies Priority onto the sibling issue"
assert_contains "${frontend_post}" '"field_id":45402402' "copies Affected Repos onto the sibling issue"

# Non-copy issues are ignored.
cat >"${state}/backend-issue.json" <<'JSON'
{"number": 22, "body": "Unrelated backend bug", "assignees": [{"login": "backenddev"}]}
JSON
if out="$(run_reverse)"; then
  echo "ok: unrelated linked issue is ignored"
else
  echo "FAIL: unrelated linked issue is ignored" >&2
  fail=1
fi
assert_contains "${out}" "not a DNS tracker copy" "explains why unrelated issues are skipped"
assert_eq "$(cat "${state}/assignee-edits.log")" "" "does not edit assignees for unrelated issues"

# Already matching values should not write, to avoid sync loops.
write_linked_backend
cat >"${state}/dns-issue.json" <<'JSON'
{"number": 43, "assignees": [{"login": "backenddev"}], "type": {"name": "Feature"}}
JSON
cat >"${state}/dns-fields.json" <<'JSON'
[
  {
    "issue_field_id": 45402402,
    "data_type": "multi_select",
    "issue_field_name": "Affected Repos",
    "multi_select_options": [
      {"id": 79466202, "name": "Frontend"},
      {"id": 79466201, "name": "Backend"}
    ]
  },
  {
    "issue_field_id": 43765427,
    "data_type": "single_select",
    "issue_field_name": "Priority",
    "single_select_option": {"id": 76592643, "name": "Urgent"}
  },
  {
    "issue_field_id": 43765430,
    "data_type": "single_select",
    "issue_field_name": "Effort",
    "single_select_option": {"id": 76592647, "name": "High"}
  }
]
JSON
cat >"${state}/frontend-issue.json" <<'JSON'
{"number": 17, "assignees": [{"login": "backenddev"}], "type": {"name": "Feature"}}
JSON
cat >"${state}/frontend-fields.json" <<'JSON'
[
  {
    "issue_field_id": 45402402,
    "data_type": "multi_select",
    "issue_field_name": "Affected Repos",
    "multi_select_options": [
      {"id": 79466201, "name": "Backend"},
      {"id": 79466202, "name": "Frontend"}
    ]
  },
  {
    "issue_field_id": 43765427,
    "data_type": "single_select",
    "issue_field_name": "Priority",
    "single_select_option": {"id": 76592643, "name": "Urgent"}
  },
  {
    "issue_field_id": 43765430,
    "data_type": "single_select",
    "issue_field_name": "Effort",
    "single_select_option": {"id": 76592647, "name": "High"}
  }
]
JSON

if out="$(run_reverse)"; then
  echo "ok: already-synced reverse path succeeds"
else
  echo "FAIL: already-synced reverse path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_eq "$(cat "${state}/assignee-edits.log")" "" "does not rewrite matching assignees"
assert_eq "$(cat "${state}/type-edits.log")" "" "does not rewrite matching issue types"
assert_eq "$(cat "${state}/dns-fields-post.json" 2>/dev/null || true)" "" "does not rewrite matching DNS fields"
assert_eq "$(cat "${state}/frontend-fields-post.json" 2>/dev/null || true)" "" "does not rewrite matching sibling fields"

if [ "${fail}" -ne 0 ]; then
  echo "sync-from-linked-issue tests failed" >&2
  exit 1
fi
echo "All sync-from-linked-issue tests passed."
