#!/usr/bin/env bash
# Unit tests for reading the Affected Repos issue field.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
SCRIPT="${ROOT}/.github/scripts/fetch-affected-repos-field.sh"
WORKFLOW="${ROOT}/.github/workflows/sync-affected-issues.yml"
SYNC="${ROOT}/.github/scripts/sync-affected-issues.sh"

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

workflow="$(cat "${WORKFLOW}")"
assert_contains "${workflow}" "field_added" "workflow runs when Affected Repos is set or changed"
assert_contains "${workflow}" "fetch-affected-repos-field.sh" "workflow fetches the Affected Repos issue field"
assert_contains "$(cat "${SYNC}")" "AFFECTED_REPOS_FIELD" "sync prefers the issue field over the body"

if [ ! -f "${SCRIPT}" ]; then
  echo "FAIL: fetch script exists (missing ${SCRIPT})" >&2
  echo "affected-repos field tests failed" >&2
  exit 1
fi
echo "ok: fetch script exists"

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT
mock_bin="${tmpdir}/bin"
mkdir -p "${mock_bin}"
cat >"${mock_bin}/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${GH_MOCK_LOG}"
if [ "${1:-}" = "api" ]; then
  cat "${GH_MOCK_JSON}"
  exit 0
fi
echo "gh mock: unexpected invocation: $*" >&2
exit 1
EOF
chmod +x "${mock_bin}/gh"

fields_json="${tmpdir}/fields.json"
cat >"${fields_json}" <<'EOF'
[
  {
    "issue_field_name": "Affected Repos",
    "data_type": "multi_select",
    "value": "Backend,DNS Stack,Frontend",
    "multi_select_options": [
      {"name": "Backend"},
      {"name": "DNS Stack"},
      {"name": "Frontend"}
    ]
  },
  {
    "issue_field_name": "Priority",
    "data_type": "single_select",
    "value": 1
  }
]
EOF

empty_json="${tmpdir}/empty.json"
printf '%s\n' '[]' >"${empty_json}"

: >"${tmpdir}/gh.log"
got="$(
  PATH="${mock_bin}:${PATH}" \
    GH_MOCK_LOG="${tmpdir}/gh.log" \
    GH_MOCK_JSON="${fields_json}" \
    SOURCE_REPO="KumpeDNS/kumpedns-dns" \
    ISSUE_NUMBER=43 \
    bash "${SCRIPT}"
)"
assert_eq "${got}" "Backend,DNS Stack,Frontend" "reads Affected Repos multi-select value"
assert_contains "$(cat "${tmpdir}/gh.log")" "repos/KumpeDNS/kumpedns-dns/issues/43/issue-field-values" "calls issue field values API"

got_empty="$(
  PATH="${mock_bin}:${PATH}" \
    GH_MOCK_LOG="${tmpdir}/gh.log" \
    GH_MOCK_JSON="${empty_json}" \
    SOURCE_REPO="KumpeDNS/kumpedns-dns" \
    ISSUE_NUMBER=42 \
    bash "${SCRIPT}"
)"
assert_eq "${got_empty}" "" "missing field yields empty"

if [ "${fail}" -ne 0 ]; then
  echo "affected-repos field tests failed" >&2
  exit 1
fi
echo "All affected-repos field tests passed."
