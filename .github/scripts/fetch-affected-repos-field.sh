#!/usr/bin/env bash
# Print the Affected Repos issue-field value for a DNS issue (comma-separated).
# Empty stdout means the field is unset. Requires: gh, jq, ISSUE_NUMBER.
set -euo pipefail

SOURCE_REPO="${SOURCE_REPO:-${GITHUB_REPOSITORY:-KumpeDNS/kumpedns-dns}}"
ISSUE_NUMBER="${ISSUE_NUMBER:?ISSUE_NUMBER is required}"

json="$(gh api "repos/${SOURCE_REPO}/issues/${ISSUE_NUMBER}/issue-field-values")"
printf '%s' "${json}" | jq -r '
  [.[] | select(.issue_field_name == "Affected Repos")]
  | .[0].value // empty
  | if type == "string" then . else tostring end
'
