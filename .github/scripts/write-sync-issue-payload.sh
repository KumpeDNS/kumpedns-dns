#!/usr/bin/env bash
# Resolve the DNS issue to sync and write payload files for sync-affected-issues.sh.
# workflow_dispatch: fetch ISSUE_NUMBER and require an open issue (not a pull request).
# issues: write the webhook payload already provided in the environment.
set -euo pipefail

SOURCE_REPO="${SOURCE_REPO:-${GITHUB_REPOSITORY:-KumpeDNS/kumpedns-dns}}"
EVENT_NAME="${EVENT_NAME:-${GITHUB_EVENT_NAME:-issues}}"
OUT_DIR="${OUT_DIR:-.}"

write_payload() {
  local number="$1" title="$2" body="$3" url="$4"
  printf '%s' "${title}" >"${OUT_DIR}/issue-title.txt"
  printf '%s' "${body}" >"${OUT_DIR}/issue-body.md"
  printf '%s' "${url}" >"${OUT_DIR}/issue-url.txt"
  printf '%s' "${number}" >"${OUT_DIR}/issue-number.txt"
}

require_issue_number() {
  local number="${ISSUE_NUMBER-}"
  if [ -z "${number}" ]; then
    echo "ISSUE_NUMBER is required" >&2
    exit 1
  fi
  if ! printf '%s' "${number}" | grep -Eq '^[1-9][0-9]*$'; then
    echo "ISSUE_NUMBER must be a positive integer, got '${number}'" >&2
    exit 1
  fi
}

if [ "${EVENT_NAME}" = "workflow_dispatch" ]; then
  require_issue_number
  json="$(gh api "repos/${SOURCE_REPO}/issues/${ISSUE_NUMBER}")"
  if printf '%s' "${json}" | jq -e '.pull_request != null' >/dev/null; then
    echo "Issue #${ISSUE_NUMBER} is a pull request; manual sync only runs on open issues." >&2
    exit 1
  fi
  state="$(printf '%s' "${json}" | jq -r '.state')"
  if [ "${state}" != "open" ]; then
    echo "Issue #${ISSUE_NUMBER} is ${state}; manual sync only runs on open issues." >&2
    exit 1
  fi
  printf '%s' "${json}" | jq -j '.title // ""' >"${OUT_DIR}/issue-title.txt"
  printf '%s' "${json}" | jq -j '.body // ""' >"${OUT_DIR}/issue-body.md"
  printf '%s' "${json}" | jq -j '.html_url // ""' >"${OUT_DIR}/issue-url.txt"
  printf '%s' "${json}" | jq -j '.number' >"${OUT_DIR}/issue-number.txt"
  exit 0
fi

require_issue_number
write_payload \
  "${ISSUE_NUMBER}" \
  "${ISSUE_TITLE-}" \
  "${ISSUE_BODY-}" \
  "${ISSUE_URL:-https://github.com/${SOURCE_REPO}/issues/${ISSUE_NUMBER}}"
