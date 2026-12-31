#!/usr/bin/env bash
# Copy a KumpeDNS/kumpedns-dns issue into Backend/Frontend when listed under Affected Repos.
# Also keeps assignees, Priority, Effort, Affected Repos, and issue type in sync on the linked issues.
# Requires: gh CLI authenticated with a token that can create issues in target repos.
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
# shellcheck source=parse-affected-repos.sh
. "${ROOT}/.github/scripts/parse-affected-repos.sh"
# shellcheck source=sync-issue-type.sh
. "${ROOT}/.github/scripts/sync-issue-type.sh"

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

SOURCE_ASSIGNEES=""
SOURCE_ISSUE_TYPE=""
SOURCE_FIELDS_JSON="[]"

load_source_metadata() {
  local source_json
  source_json="$(gh api "repos/${SOURCE_REPO}/issues/${ISSUE_NUMBER}")"
  SOURCE_ASSIGNEES="$(printf '%s' "${source_json}" | jq -r '[.assignees[].login] | join(",")')"
  SOURCE_ISSUE_TYPE="$(issue_type_name_from_json "${source_json}")"
  SOURCE_FIELDS_JSON="$(gh api "repos/${SOURCE_REPO}/issues/${ISSUE_NUMBER}/issue-field-values")"
}

find_synced_issue() {
  local slug="$1"
  if [ "${DRY_RUN}" = "1" ]; then
    return 1
  fi
  local q="\"${SYNC_MARKER}\" in:body repo:${slug}"
  gh issue list --repo "${slug}" --state all --search "${q}" --limit 5 --json number,url \
    --jq '.[0] | select(.number != null) | "\(.number) \(.url)"'
}

source_field_entry() {
  local name="$1"
  printf '%s' "${SOURCE_FIELDS_JSON}" | jq -c --arg name "${name}" '
    [.[] | select(.issue_field_name == $name)] | .[0] // empty
  '
}

source_field_write_value() {
  local name="$1"
  printf '%s' "${SOURCE_FIELDS_JSON}" | jq -c --arg name "${name}" '
    [.[] | select(.issue_field_name == $name)] | .[0] as $field
    | if $field == null then
        empty
      elif $field.data_type == "single_select" then
        $field.single_select_option.name // empty
      elif $field.data_type == "multi_select" then
        [$field.multi_select_options[]?.name]
      else
        $field.value
      end
  '
}

target_field_id() {
  local fields_json="$1"
  local name="$2"
  printf '%s' "${fields_json}" | jq -r --arg name "${name}" '
    [.[] | select(.issue_field_name == $name)] | .[0].issue_field_id // empty
  '
}

sync_assignees() {
  local slug="$1"
  local number="$2"
  local target_assignees login
  local -a source_list=()
  local -a target_list=()

  target_assignees="$(
    gh api "repos/${slug}/issues/${number}" --jq '[.assignees[].login] | join(",")'
  )"

  if [ -n "${SOURCE_ASSIGNEES}" ]; then
    IFS=',' read -r -a source_list <<<"${SOURCE_ASSIGNEES}"
  fi
  if [ -n "${target_assignees}" ]; then
    IFS=',' read -r -a target_list <<<"${target_assignees}"
  fi

  if [ "${#source_list[@]}" -gt 0 ]; then
    for login in "${source_list[@]}"; do
      [ -n "${login}" ] || continue
      case ",${target_assignees}," in
        *",${login},"*) ;;
        *)
          if ! gh issue edit "${number}" --repo "${slug}" --add-assignee "${login}" >/dev/null; then
            echo "Warning: could not assign ${login} on ${slug}#${number}" >&2
          fi
          ;;
      esac
    done
  fi

  if [ "${#target_list[@]}" -gt 0 ]; then
    for login in "${target_list[@]}"; do
      [ -n "${login}" ] || continue
      case ",${SOURCE_ASSIGNEES}," in
        *",${login},"*) ;;
        *)
          if ! gh issue edit "${number}" --repo "${slug}" --remove-assignee "${login}" >/dev/null; then
            echo "Warning: could not unassign ${login} on ${slug}#${number}" >&2
          fi
          ;;
      esac
    done
  fi
}

sync_issue_fields() {
  local slug="$1"
  local number="$2"
  local name field_id value payload='[]'
  local target_fields source_entry

  target_fields="$(gh api "repos/${slug}/issues/${number}/issue-field-values")"

  for name in Priority Effort "Affected Repos"; do
    source_entry="$(source_field_entry "${name}")"
    value="$(source_field_write_value "${name}")"
    if [ -n "${source_entry}" ] && [ -n "${value}" ] && [ "${value}" != "[]" ]; then
      field_id="$(printf '%s' "${source_entry}" | jq -r '.issue_field_id')"
      payload="$(
        jq -c --argjson id "${field_id}" --argjson value "${value}" \
          '. + [{field_id: $id, value: $value}]' <<<"${payload}"
      )"
    else
      field_id="$(target_field_id "${target_fields}" "${name}")"
      if [ -n "${field_id}" ]; then
        gh api --method DELETE \
          "repos/${slug}/issues/${number}/issue-field-values/${field_id}" >/dev/null
      fi
    fi
  done

  if [ "${payload}" != "[]" ]; then
    gh api --method POST \
      "repos/${slug}/issues/${number}/issue-field-values" \
      --input - <<<"{\"issue_field_values\":${payload}}" >/dev/null
  fi
}

sync_linked_issue_metadata() {
  local slug="$1"
  local number="$2"
  local url="$3"

  if [ "${DRY_RUN}" = "1" ]; then
    echo "DRY_RUN: would sync assignees, fields, and issue type to ${slug}#${number:-dry-run}"
    return 0
  fi

  sync_assignees "${slug}" "${number}"
  sync_issue_fields "${slug}" "${number}"
  sync_issue_type "${slug}" "${number}" "${SOURCE_ISSUE_TYPE}"
  echo "Synced assignees, Priority, Effort, Affected Repos, and issue type to ${url}"
}

create_synced_issue() {
  local label="$1"
  local slug
  slug="$(affected_repo_slug "${label}")"
  [ -n "${slug}" ] || return 0

  local existing number url
  existing="$(find_synced_issue "${slug}" || true)"
  if [ -n "${existing}" ]; then
    number="${existing%% *}"
    url="${existing#* }"
    echo "Already synced to ${slug} (${SYNC_MARKER}); updating linked fields"
    already+=("${slug}")
    sync_linked_issue_metadata "${slug}" "${number}" "${url}"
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
    sync_linked_issue_metadata "${slug}" "" "${slug}#(dry-run)"
    return 0
  fi

  url="$(
    gh issue create \
      --repo "${slug}" \
      --title "${title}" \
      --body "${body}"
  )"
  echo "Created ${url}"
  created_links+=("${url}")
  number="${url##*/}"
  sync_linked_issue_metadata "${slug}" "${number}" "${url}"
}

load_source_metadata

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
  echo "Updated linked issue fields on existing synced issues."
fi
