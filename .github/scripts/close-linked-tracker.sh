#!/usr/bin/env bash
# If a DNS issue does not include DNS Stack in Affected Repos, treat it as a
# tracker for the linked Backend/Frontend issues:
#   - close the DNS issue when every linked issue is closed
#   - reopen the DNS issue when a linked issue is open again
# Requires: gh, jq.
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
# shellcheck source=parse-affected-repos.sh
. "${ROOT}/.github/scripts/parse-affected-repos.sh"
# shellcheck source=parse-synced-from.sh
. "${ROOT}/.github/scripts/parse-synced-from.sh"

SOURCE_REPO="${SOURCE_REPO:-KumpeDNS/kumpedns-dns}"
BACKEND_REPO="${BACKEND_REPO:-KumpeDNS/kumpedns-backend}"
FRONTEND_REPO="${FRONTEND_REPO:-KumpeDNS/kumpedns-frontend}"
ISSUE_NUMBER="${ISSUE_NUMBER-}"
LINKED_REPO="${LINKED_REPO-}"
LINKED_ISSUE_NUMBER="${LINKED_ISSUE_NUMBER-}"
SCAN_OPEN="${SCAN_OPEN:-0}"
DRY_RUN="${DRY_RUN:-0}"

SYNC_MARKER_PREFIX="synced-from:"

linked_body_matches_source() {
  local body="$1"
  local number="$2"
  printf '%s' "${body}" | grep -Eq "synced-from: ${SOURCE_REPO}#${number}([^0-9]|$)"
}

fetch_affected_repos_field() {
  local number="$1"
  ISSUE_NUMBER="${number}" SOURCE_REPO="${SOURCE_REPO}" \
    bash "${ROOT}/.github/scripts/fetch-affected-repos-field.sh"
}

list_linked_issues() {
  local slug="$1"
  local number="$2"
  local marker="${SYNC_MARKER_PREFIX} ${SOURCE_REPO}#${number}"
  local json

  json="$(
    gh issue list --repo "${slug}" --state all --search "\"${marker}\" in:body repo:${slug}" \
      --limit 20 --json number,state,url,body
  )"
  printf '%s' "${json}" | jq -c --arg repo "${SOURCE_REPO}" --arg number "${number}" --arg slug "${slug}" '
    [.[] | select(.body | test("synced-from: " + $repo + "#" + $number + "([^0-9]|$)"))]
    | .[] | {number, state, url, repo: $slug}
  '
}

close_or_reopen_tracker() {
  local number="$1"
  local issue_json state body field linked="" item linked_state
  local open_links=() closed_links=()
  local comment

  issue_json="$(gh api "repos/${SOURCE_REPO}/issues/${number}")"
  if printf '%s' "${issue_json}" | jq -e '.pull_request != null' >/dev/null; then
    echo "Skipping ${SOURCE_REPO}#${number}: pull request."
    return 0
  fi

  state="$(printf '%s' "${issue_json}" | jq -r '.state')"
  body="$(printf '%s' "${issue_json}" | jq -r '.body // ""')"
  field="$(fetch_affected_repos_field "${number}" || true)"

  if affected_repos_include_dns_stack "${field}" "${body}"; then
    echo "${SOURCE_REPO}#${number} includes DNS Stack — leaving it open/closed as-is."
    return 0
  fi

  while IFS= read -r item; do
    [ -n "${item}" ] || continue
    linked+="${item}"$'\n'
  done < <(
    list_linked_issues "${BACKEND_REPO}" "${number}"
    list_linked_issues "${FRONTEND_REPO}" "${number}"
  )

  if [ -z "${linked}" ]; then
    echo "${SOURCE_REPO}#${number} has no linked Backend/Frontend issues yet."
    return 0
  fi

  while IFS= read -r item; do
    [ -n "${item}" ] || continue
    linked_state="$(printf '%s' "${item}" | jq -r '.state')"
    if [ "${linked_state}" = "OPEN" ] || [ "${linked_state}" = "open" ]; then
      open_links+=("$(printf '%s' "${item}" | jq -r '.url')")
    else
      closed_links+=("$(printf '%s' "${item}" | jq -r '.url')")
    fi
  done <<<"${linked}"

  if [ "${#open_links[@]}" -eq 0 ]; then
    if [ "${state}" = "closed" ]; then
      echo "${SOURCE_REPO}#${number} is already closed."
      return 0
    fi
    comment="Closed automatically because **DNS Stack** is not in Affected Repos and every linked issue is closed:"
    local url
    for url in "${closed_links[@]}"; do
      comment+=$'\n'"- ${url}"
    done
    if [ "${DRY_RUN}" = "1" ]; then
      echo "DRY_RUN: would close ${SOURCE_REPO}#${number}"
      return 0
    fi
    gh issue close "${number}" --repo "${SOURCE_REPO}" --comment "${comment}"
    echo "Closed ${SOURCE_REPO}#${number}"
    return 0
  fi

  if [ "${state}" = "closed" ]; then
    comment="Reopened automatically because **DNS Stack** is not in Affected Repos and a linked issue is open again:"
    local url
    for url in "${open_links[@]}"; do
      comment+=$'\n'"- ${url}"
    done
    if [ "${DRY_RUN}" = "1" ]; then
      echo "DRY_RUN: would reopen ${SOURCE_REPO}#${number}"
      return 0
    fi
    gh issue reopen "${number}" --repo "${SOURCE_REPO}" --comment "${comment}"
    echo "Reopened ${SOURCE_REPO}#${number}"
    return 0
  fi

  echo "${SOURCE_REPO}#${number} still has open linked issue(s)."
}

resolve_issue_number_from_linked() {
  local linked_json body number
  linked_json="$(gh api "repos/${LINKED_REPO}/issues/${LINKED_ISSUE_NUMBER}")"
  body="$(printf '%s' "${linked_json}" | jq -r '.body // ""')"
  number="$(parse_source_issue_number "${body}")"
  if [ -z "${number}" ]; then
    echo "Linked issue ${LINKED_REPO}#${LINKED_ISSUE_NUMBER} is not a DNS tracker copy."
    return 1
  fi
  printf '%s' "${number}"
}

if [ -n "${LINKED_REPO}" ] && [ -n "${LINKED_ISSUE_NUMBER}" ]; then
  ISSUE_NUMBER="$(resolve_issue_number_from_linked)" || exit 0
fi

if [ "${SCAN_OPEN}" = "1" ]; then
  while IFS= read -r number; do
    [ -n "${number}" ] || continue
    close_or_reopen_tracker "${number}"
  done < <(gh issue list --repo "${SOURCE_REPO}" --state open --limit 200 --json number --jq '.[].number')
  exit 0
fi

if [ -z "${ISSUE_NUMBER}" ]; then
  echo "ISSUE_NUMBER, LINKED_ISSUE_NUMBER, or SCAN_OPEN=1 is required" >&2
  exit 1
fi

close_or_reopen_tracker "${ISSUE_NUMBER}"
