#!/usr/bin/env bash
# Copy a KumpeDNS/kumpedns-dns issue into Backend/Frontend when listed under Affected Repos.
# Requires: gh CLI authenticated with a token that can create issues in target repos.
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
# shellcheck source=parse-affected-repos.sh
. "${ROOT}/.github/scripts/parse-affected-repos.sh"

SOURCE_REPO="${SOURCE_REPO:-KumpeDNS/kumpedns-dns}"
ISSUE_NUMBER="${ISSUE_NUMBER:?ISSUE_NUMBER is required}"
ISSUE_TITLE="${ISSUE_TITLE:?ISSUE_TITLE is required}"
ISSUE_BODY="${ISSUE_BODY-}"
ISSUE_URL="${ISSUE_URL:-https://github.com/${SOURCE_REPO}/issues/${ISSUE_NUMBER}}"
AFFECTED_REPOS_FIELD="${AFFECTED_REPOS_FIELD-}"
DRY_RUN="${DRY_RUN:-0}"

SYNC_MARKER_PREFIX="synced-from:"
SYNC_MARKER="${SYNC_MARKER_PREFIX} ${SOURCE_REPO}#${ISSUE_NUMBER}"

if [ -z "${AFFECTED_REPOS_FIELD}" ] && [ -f affected-repos-field.txt ]; then
  AFFECTED_REPOS_FIELD="$(cat affected-repos-field.txt)"
fi

# Prefer the sidebar issue field; fall back to the issue body for older forms.
if [ -n "${AFFECTED_REPOS_FIELD}" ]; then
  targets="$(parse_affected_repo_selection "${AFFECTED_REPOS_FIELD}")"
else
  targets="$(parse_affected_repos "${ISSUE_BODY}")"
fi
if [ -z "${targets}" ]; then
  echo "No Backend/Frontend targets in Affected Repos — nothing to sync."
  exit 0
fi

created_links=()
already=()

issue_exists_in_target() {
  local slug="$1"
  if [ "${DRY_RUN}" = "1" ]; then
    return 1
  fi
  # Search open+closed for our sync marker in the body.
  local q="\"${SYNC_MARKER}\" in:body repo:${slug}"
  local count
  count="$(gh issue list --repo "${slug}" --state all --search "${q}" --limit 5 --json number --jq 'length')"
  [ "${count}" != "0" ] && [ -n "${count}" ]
}

create_synced_issue() {
  local label="$1"
  local slug
  slug="$(affected_repo_slug "${label}")"
  [ -n "${slug}" ] || return 0

  if issue_exists_in_target "${slug}"; then
    echo "Already synced to ${slug} (${SYNC_MARKER})"
    already+=("${slug}")
    return 0
  fi

  local body
  body="$(
    cat <<EOF
<!-- ${SYNC_MARKER} -->

> **Synced from** [${SOURCE_REPO}#${ISSUE_NUMBER}](${ISSUE_URL})
>
> This issue was opened because **Affected Repos** on the DNS tracker includes **${label}**.

## Original title

${ISSUE_TITLE}

## Original body

${ISSUE_BODY}
EOF
  )"

  local title="${ISSUE_TITLE}"
  # Avoid double-prefix if already tagged
  case "${title}" in
    "[${label}]"* | "[dns]"* | "[DNS]"*) ;;
    *) title="[${label}] ${title}" ;;
  esac

  if [ "${DRY_RUN}" = "1" ]; then
    echo "DRY_RUN: would create issue in ${slug}: ${title}"
    created_links+=("${slug}#(dry-run)")
    return 0
  fi

  local url
  url="$(
    gh issue create \
      --repo "${slug}" \
      --title "${title}" \
      --body "${body}"
  )"
  echo "Created ${url}"
  created_links+=("${url}")
}

for label in ${targets}; do
  create_synced_issue "${label}"
done

if [ "${#created_links[@]}" -gt 0 ] && [ "${DRY_RUN}" != "1" ]; then
  comment="### Affected repo sync"$'\n'$'\n'
  comment+="Created tracking issue(s) from **Affected Repos**:"$'\n'
  for link in "${created_links[@]}"; do
    comment+="- ${link}"$'\n'
  done
  gh issue comment "${ISSUE_NUMBER}" --repo "${SOURCE_REPO}" --body "${comment}"
elif [ "${#already[@]}" -gt 0 ]; then
  echo "All selected targets already have synced issues."
fi
