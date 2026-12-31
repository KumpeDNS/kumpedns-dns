#!/usr/bin/env bash
# Unit tests for copying assignees and issue fields onto linked Backend/Frontend issues.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
SCRIPT="${ROOT}/.github/scripts/sync-affected-issues.sh"
WORKFLOW="${ROOT}/.github/workflows/sync-affected-issues.yml"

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

workflow="$(cat "${WORKFLOW}")"
assert_contains "${workflow}" "assigned, unassigned" "workflow reruns when assignees change"
assert_contains "${workflow}" "field_added, field_removed" "workflow reruns when issue fields change"
assert_contains "${workflow}" "typed, untyped" "workflow reruns when issue type changes"
assert_contains "${workflow}" "Priority, Effort, Affected Repos, and issue type" "workflow documents field and type sync"
assert_contains "${workflow}" "close-linked-tracker.sh" "sync also re-evaluates tracker close"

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

apply_jq() {
  local json="$1"
  shift
  if [ "${1:-}" = "--jq" ]; then
    printf '%s' "${json}" | jq -r "$2"
  else
    printf '%s\n' "${json}"
  fi
}

if [ "${cmd}" = "api" ]; then
  method="GET"
  jq_filter=""
  path=""
  input=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --method)
        method="$2"
        shift 2
        ;;
      --jq)
        jq_filter="$2"
        shift 2
        ;;
      --input)
        if [ "$2" = "-" ]; then
          input="$(cat)"
        else
          input="$(cat "$2")"
        fi
        shift 2
        ;;
      *)
        path="$1"
        shift
        ;;
    esac
  done

  if [ "${method}" = "GET" ] && [ "${path}" = "repos/KumpeDNS/kumpedns-dns/issues/43" ]; then
    json="$(cat "${state}/source-issue.json")"
    if [ -n "${jq_filter}" ]; then
      printf '%s' "${json}" | jq -r "${jq_filter}"
    else
      printf '%s\n' "${json}"
    fi
    exit 0
  fi
  if [ "${method}" = "GET" ] && [ "${path}" = "repos/KumpeDNS/kumpedns-dns/issues/43/issue-field-values" ]; then
    cat "${state}/source-fields.json"
    exit 0
  fi
  if [ "${method}" = "GET" ] && [[ "${path}" =~ ^repos/KumpeDNS/kumpedns-backend/issues/([0-9]+)$ ]]; then
    json="$(cat "${state}/backend-issue.json")"
    if [ -n "${jq_filter}" ]; then
      printf '%s' "${json}" | jq -r "${jq_filter}"
    else
      printf '%s\n' "${json}"
    fi
    exit 0
  fi
  if [ "${method}" = "GET" ] && [[ "${path}" =~ ^repos/KumpeDNS/kumpedns-backend/issues/([0-9]+)/issue-field-values$ ]]; then
    cat "${state}/backend-fields.json"
    exit 0
  fi
  if [ "${method}" = "POST" ] && [[ "${path}" =~ ^repos/KumpeDNS/kumpedns-backend/issues/([0-9]+)/issue-field-values$ ]]; then
    printf '%s\n' "${input}" >"${state}/backend-fields-post.json"
    printf '%s\n' "${input}"
    exit 0
  fi
  if [ "${method}" = "DELETE" ] && [[ "${path}" =~ ^repos/KumpeDNS/kumpedns-backend/issues/([0-9]+)/issue-field-values/([0-9]+)$ ]]; then
    printf '%s\n' "${path}" >>"${state}/backend-fields-delete.log"
    exit 0
  fi
  echo "gh mock: unexpected api ${method} ${path}" >&2
  exit 1
fi

if [ "${cmd}" = "issue" ]; then
  sub="${1:-}"
  shift || true
  case "${sub}" in
    list)
      if [ -f "${state}/backend-linked.json" ]; then
        json="$(cat "${state}/backend-linked.json")"
      else
        json='[]'
      fi
      jq_filter=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --jq) jq_filter="$2"; shift 2 ;;
          *) shift ;;
        esac
      done
      if [ -n "${jq_filter}" ]; then
        printf '%s' "${json}" | jq -r "${jq_filter}"
      else
        printf '%s\n' "${json}"
      fi
      exit 0
      ;;
    create)
      repo=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --repo) repo="$2"; shift 2 ;;
          *) shift ;;
        esac
      done
      printf '%s\n' "https://github.com/${repo}/issues/12"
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
    comment)
      exit 0
      ;;
  esac
fi

echo "gh mock: unexpected invocation: ${cmd} $*" >&2
exit 1
EOF
chmod +x "${mock_bin}/gh"

write_source_issue() {
  cat >"${state}/source-issue.json" <<'JSON'
{
  "number": 43,
  "title": "[feature] DNAME Records",
  "assignees": [{"login": "justinkumpe"}],
  "type": {"name": "Feature"}
}
JSON
}

write_source_fields() {
  cat >"${state}/source-fields.json" <<'JSON'
[
  {
    "issue_field_id": 45402402,
    "data_type": "multi_select",
    "issue_field_name": "Affected Repos",
    "value": "Backend,DNS Stack,Frontend",
    "multi_select_options": [
      {"id": 79466201, "name": "Backend"},
      {"id": 79466200, "name": "DNS Stack"},
      {"id": 79466202, "name": "Frontend"}
    ]
  },
  {
    "issue_field_id": 43765427,
    "data_type": "single_select",
    "issue_field_name": "Priority",
    "value": 76592644,
    "single_select_option": {"id": 76592644, "name": "High"}
  },
  {
    "issue_field_id": 43765430,
    "data_type": "single_select",
    "issue_field_name": "Effort",
    "value": 76592648,
    "single_select_option": {"id": 76592648, "name": "Medium"}
  }
]
JSON
}

run_sync() {
  : >"${tmpdir}/gh.log"
  : >"${state}/assignee-edits.log"
  : >"${state}/type-edits.log"
  : >"${state}/backend-fields-delete.log"
  rm -f "${state}/backend-fields-post.json"
  (
    cd "${tmpdir}"
    env \
      PATH="${mock_bin}:${PATH}" \
      GH_MOCK_LOG="${tmpdir}/gh.log" \
      GH_MOCK_STATE="${state}" \
      SOURCE_REPO="KumpeDNS/kumpedns-dns" \
      ISSUE_NUMBER=43 \
      ISSUE_TITLE="[feature] DNAME Records" \
      ISSUE_BODY="Need DNAME support" \
      ISSUE_URL="https://github.com/KumpeDNS/kumpedns-dns/issues/43" \
      AFFECTED_REPOS_FIELD="Backend,DNS Stack" \
      bash "${SCRIPT}"
  )
}

# Creating a linked issue copies assignees and fields.
write_source_issue
write_source_fields
rm -f "${state}/backend-linked.json"
cat >"${state}/backend-issue.json" <<'JSON'
{"number": 12, "assignees": [], "type": {"name": "Bug"}}
JSON
echo '[]' >"${state}/backend-fields.json"

if out="$(run_sync)"; then
  echo "ok: create path succeeds"
else
  echo "FAIL: create path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "${out}" "Created https://github.com/KumpeDNS/kumpedns-backend/issues/12" "creates backend tracking issue"
assert_contains "$(cat "${state}/assignee-edits.log")" "add justinkumpe KumpeDNS/kumpedns-backend#12" "copies assignee onto new linked issue"
assert_contains "$(cat "${state}/type-edits.log")" "set Feature KumpeDNS/kumpedns-backend#12" "copies Feature type onto new linked issue"
post="$(cat "${state}/backend-fields-post.json" 2>/dev/null || true)"
assert_contains "${post}" '"field_id":43765427' "posts Priority field id"
assert_contains "${post}" '"value":"High"' "posts Priority option name"
assert_contains "${post}" '"field_id":43765430' "posts Effort field id"
assert_contains "${post}" '"value":"Medium"' "posts Effort option name"
assert_contains "${post}" '"field_id":45402402' "posts Affected Repos field id"
assert_contains "${post}" '"Backend"' "posts Affected Repos Backend"
assert_contains "${post}" '"DNS Stack"' "posts Affected Repos DNS Stack"
assert_contains "${post}" '"Frontend"' "posts Affected Repos Frontend"

# Existing linked issues are updated instead of skipped.
cat >"${state}/backend-linked.json" <<'JSON'
[{"number": 12, "url": "https://github.com/KumpeDNS/kumpedns-backend/issues/12"}]
JSON
cat >"${state}/backend-issue.json" <<'JSON'
{"number": 12, "assignees": [{"login": "someoneelse"}], "type": {"name": "Bug"}}
JSON
cat >"${state}/backend-fields.json" <<'JSON'
[
  {
    "issue_field_id": 43765427,
    "data_type": "single_select",
    "issue_field_name": "Priority",
    "single_select_option": {"id": 1, "name": "Low"}
  }
]
JSON

if out="$(run_sync)"; then
  echo "ok: update path succeeds"
else
  echo "FAIL: update path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "${out}" "Already synced to KumpeDNS/kumpedns-backend" "finds existing linked issue"
assert_contains "${out}" "Updated linked issue fields on existing synced issues." "reports field update"
assert_not_contains "$(cat "${tmpdir}/gh.log")" "issue create" "does not recreate linked issue"
assert_contains "$(cat "${state}/assignee-edits.log")" "add justinkumpe KumpeDNS/kumpedns-backend#12" "adds missing source assignee"
assert_contains "$(cat "${state}/assignee-edits.log")" "remove someoneelse KumpeDNS/kumpedns-backend#12" "removes assignee not on source"
assert_contains "$(cat "${state}/type-edits.log")" "set Feature KumpeDNS/kumpedns-backend#12" "updates linked issue type from Bug to Feature"
post="$(cat "${state}/backend-fields-post.json" 2>/dev/null || true)"
assert_contains "${post}" '"value":"High"' "updates Priority on existing linked issue"

# Matching issue types are left alone.
cat >"${state}/backend-issue.json" <<'JSON'
{"number": 12, "assignees": [{"login": "justinkumpe"}], "type": {"name": "Feature"}}
JSON
if out="$(run_sync)"; then
  echo "ok: matching-type path succeeds"
else
  echo "FAIL: matching-type path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_eq "$(cat "${state}/type-edits.log")" "" "does not rewrite a matching issue type"

# Clearing the source issue type removes it on the linked issue.
cat >"${state}/source-issue.json" <<'JSON'
{
  "number": 43,
  "title": "[feature] DNAME Records",
  "assignees": [{"login": "justinkumpe"}],
  "type": null
}
JSON
cat >"${state}/backend-issue.json" <<'JSON'
{"number": 12, "assignees": [{"login": "justinkumpe"}], "type": {"name": "Feature"}}
JSON
if out="$(run_sync)"; then
  echo "ok: clear-type path succeeds"
else
  echo "FAIL: clear-type path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
assert_contains "$(cat "${state}/type-edits.log")" "remove KumpeDNS/kumpedns-backend#12" "clears linked issue type when source is untyped"

# Clearing a source field deletes it on the linked issue.
write_source_issue
cat >"${state}/source-fields.json" <<'JSON'
[
  {
    "issue_field_id": 45402402,
    "data_type": "multi_select",
    "issue_field_name": "Affected Repos",
    "value": "Backend",
    "multi_select_options": [{"id": 79466201, "name": "Backend"}]
  }
]
JSON
cat >"${state}/backend-linked.json" <<'JSON'
[{"number": 12, "url": "https://github.com/KumpeDNS/kumpedns-backend/issues/12"}]
JSON
cat >"${state}/backend-issue.json" <<'JSON'
{"number": 12, "assignees": [{"login": "justinkumpe"}]}
JSON
cat >"${state}/backend-fields.json" <<'JSON'
[
  {
    "issue_field_id": 43765427,
    "data_type": "single_select",
    "issue_field_name": "Priority",
    "single_select_option": {"id": 76592644, "name": "High"}
  },
  {
    "issue_field_id": 43765430,
    "data_type": "single_select",
    "issue_field_name": "Effort",
    "single_select_option": {"id": 76592648, "name": "Medium"}
  },
  {
    "issue_field_id": 45402402,
    "data_type": "multi_select",
    "issue_field_name": "Affected Repos",
    "multi_select_options": [{"id": 79466201, "name": "Backend"}]
  }
]
JSON

if out="$(run_sync)"; then
  echo "ok: clear-field path succeeds"
else
  echo "FAIL: clear-field path succeeds" >&2
  echo "${out}" >&2
  fail=1
fi
deletes="$(cat "${state}/backend-fields-delete.log" 2>/dev/null || true)"
assert_contains "${deletes}" "issue-field-values/43765427" "clears Priority when source is unset"
assert_contains "${deletes}" "issue-field-values/43765430" "clears Effort when source is unset"
post="$(cat "${state}/backend-fields-post.json" 2>/dev/null || true)"
assert_contains "${post}" '"field_id":45402402' "keeps Affected Repos in sync"

if [ "${fail}" -ne 0 ]; then
  echo "sync-linked-issue-fields tests failed" >&2
  exit 1
fi
echo "All sync-linked-issue-fields tests passed."
