#!/usr/bin/env bash
# Copy assignees, Priority, Effort, Affected Repos, and issue type from a linked
# Backend/Frontend issue back to the DNS tracker and the sibling linked issue.
# No-ops when the linked issue is not a synced copy or the values already match.
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
# shellcheck source=parse-synced-from.sh
. "${ROOT}/.github/scripts/parse-synced-from.sh"
# shellcheck source=sync-issue-type.sh
. "${ROOT}/.github/scripts/sync-issue-type.sh"

SOURCE_REPO="${SOURCE_REPO:-KumpeDNS/kumpedns-dns}"
BACKEND_REPO="${BACKEND_REPO:-KumpeDNS/kumpedns-backend}"
FRONTEND_REPO="${FRONTEND_REPO:-KumpeDNS/kumpedns-frontend}"
LINKED_REPO="${LINKED_REPO:?LINKED_REPO is required}"
LINKED_ISSUE_NUMBER="${LINKED_ISSUE_NUMBER:?LINKED_ISSUE_NUMBER is required}"
DRY_RUN="${DRY_RUN:-0}"

field_entry() {
  local fields_json="$1"
  local name="$2"
  printf '%s' "${fields_json}" | jq -c --arg name "${name}" '
    [.[] | select(.issue_field_name == $name)] | .[0] // empty
  '
}

field_write_value() {
  local fields_json="$1"
  local name="$2"
  printf '%s' "${fields_json}" | jq -c --arg name "${name}" '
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

field_id_from_fields() {
  local fields_json="$1"
  local name="$2"
  printf '%s' "${fields_json}" | jq -r --arg name "${name}" '
    [.[] | select(.issue_field_name == $name)] | .[0].issue_field_id // empty
  '
}

sync_assignees() {
  local slug="$1"
  local number="$2"
  local source_assignees="$3"
  local target_assignees login
  local -a source_list=()
  local -a target_list=()

  target_assignees="$(
    gh api "repos/${slug}/issues/${number}" --jq '[.assignees[].login] | join(",")'
  )"
  if [ "${target_assignees}" = "${source_assignees}" ]; then
    return 0
  fi

  if [ -n "${source_assignees}" ]; then
    IFS=',' read -r -a source_list <<<"${source_assignees}"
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
          if [ "${DRY_RUN}" = "1" ]; then
            echo "DRY_RUN: would assign ${login} on ${slug}#${number}"
          elif ! gh issue edit "${number}" --repo "${slug}" --add-assignee "${login}" >/dev/null; then
            echo "Warning: could not assign ${login} on ${slug}#${number}" >&2
          fi
          ;;
      esac
    done
  fi

  if [ "${#target_list[@]}" -gt 0 ]; then
    for login in "${target_list[@]}"; do
      [ -n "${login}" ] || continue
      case ",${source_assignees}," in
        *",${login},"*) ;;
        *)
          if [ "${DRY_RUN}" = "1" ]; then
            echo "DRY_RUN: would unassign ${login} on ${slug}#${number}"
          elif ! gh issue edit "${number}" --repo "${slug}" --remove-assignee "${login}" >/dev/null; then
            echo "Warning: could not unassign ${login} on ${slug}#${number}" >&2
          fi
          ;;
      esac
    done
  fi
}

normalized_field_value() {
  local fields_json="$1"
  local name="$2"
  printf '%s' "${fields_json}" | jq -c --arg name "${name}" '
    [.[] | select(.issue_field_name == $name)] | .[0] as $field
    | if $field == null then
        null
      elif $field.data_type == "single_select" then
        $field.single_select_option.name // null
      elif $field.data_type == "multi_select" then
        [$field.multi_select_options[]?.name] | sort
      else
        $field.value
      end
  '
}

fields_already_match() {
  local source_fields="$1"
  local target_fields="$2"
  local name
  for name in Priority Effort "Affected Repos"; do
    if [ "$(normalized_field_value "${source_fields}" "${name}")" != "$(normalized_field_value "${target_fields}" "${name}")" ]; then
      return 1
    fi
  done
  return 0
}

sync_priority_effort() {
  local slug="$1"
  local number="$2"
  local source_fields="$3"
  local name field_id value payload='[]'
  local target_fields source_entry

  target_fields="$(gh api "repos/${slug}/issues/${number}/issue-field-values")"
  if fields_already_match "${source_fields}" "${target_fields}"; then
    return 0
  fi

  for name in Priority Effort "Affected Repos"; do
    source_entry="$(field_entry "${source_fields}" "${name}")"
    value="$(field_write_value "${source_fields}" "${name}")"
    if [ -n "${source_entry}" ] && [ -n "${value}" ] && [ "${value}" != "[]" ]; then
      field_id="$(printf '%s' "${source_entry}" | jq -r '.issue_field_id')"
      payload="$(
        jq -c --argjson id "${field_id}" --argjson value "${value}" \
          '. + [{field_id: $id, value: $value}]' <<<"${payload}"
      )"
    else
      field_id="$(field_id_from_fields "${target_fields}" "${name}")"
      if [ -n "${field_id}" ]; then
        if [ "${DRY_RUN}" = "1" ]; then
          echo "DRY_RUN: would clear ${name} on ${slug}#${number}"
        else
          gh api --method DELETE \
            "repos/${slug}/issues/${number}/issue-field-values/${field_id}" >/dev/null
        fi
      fi
    fi
  done

  if [ "${payload}" != "[]" ]; then
    if [ "${DRY_RUN}" = "1" ]; then
      echo "DRY_RUN: would POST fields to ${slug}#${number}: ${payload}"
    else
      gh api --method POST \
        "repos/${slug}/issues/${number}/issue-field-values" \
        --input - <<<"{\"issue_field_values\":${payload}}" >/dev/null
    fi
  fi
}

find_sibling_issue() {
  local slug="$1"
  local source_number="$2"
  local marker="synced-from: ${SOURCE_REPO}#${source_number}"
  gh issue list --repo "${slug}" --state all --search "\"${marker}\" in:body repo:${slug}" \
    --limit 5 --json number,body \
    | jq -r --arg repo "${SOURCE_REPO}" --arg number "${source_number}" \
      '[.[] | select(.body | test("synced-from: " + $repo + "#" + $number + "([^0-9]|$)"))] | .[0].number // empty'
}

linked_json="$(gh api "repos/${LINKED_REPO}/issues/${LINKED_ISSUE_NUMBER}")"
linked_body="$(printf '%s' "${linked_json}" | jq -r '.body // ""')"
SOURCE_ISSUE_NUMBER="$(parse_source_issue_number "${linked_body}")"
if [ -z "${SOURCE_ISSUE_NUMBER}" ]; then
  echo "Linked issue ${LINKED_REPO}#${LINKED_ISSUE_NUMBER} is not a DNS tracker copy."
  exit 0
fi

SOURCE_ASSIGNEES="$(printf '%s' "${linked_json}" | jq -r '[.assignees[].login] | join(",")')"
SOURCE_ISSUE_TYPE="$(issue_type_name_from_json "${linked_json}")"
SOURCE_FIELDS_JSON="$(gh api "repos/${LINKED_REPO}/issues/${LINKED_ISSUE_NUMBER}/issue-field-values")"

echo "Syncing assignees, Priority, Effort, Affected Repos, and issue type from ${LINKED_REPO}#${LINKED_ISSUE_NUMBER} to ${SOURCE_REPO}#${SOURCE_ISSUE_NUMBER}"
sync_assignees "${SOURCE_REPO}" "${SOURCE_ISSUE_NUMBER}" "${SOURCE_ASSIGNEES}"
sync_priority_effort "${SOURCE_REPO}" "${SOURCE_ISSUE_NUMBER}" "${SOURCE_FIELDS_JSON}"
sync_issue_type "${SOURCE_REPO}" "${SOURCE_ISSUE_NUMBER}" "${SOURCE_ISSUE_TYPE}"

for sibling in "${BACKEND_REPO}" "${FRONTEND_REPO}"; do
  [ "${sibling}" = "${LINKED_REPO}" ] && continue
  sibling_number="$(find_sibling_issue "${sibling}" "${SOURCE_ISSUE_NUMBER}" || true)"
  [ -n "${sibling_number}" ] || continue
  echo "Syncing assignees, Priority, Effort, Affected Repos, and issue type to ${sibling}#${sibling_number}"
  sync_assignees "${sibling}" "${sibling_number}" "${SOURCE_ASSIGNEES}"
  sync_priority_effort "${sibling}" "${sibling_number}" "${SOURCE_FIELDS_JSON}"
  sync_issue_type "${sibling}" "${sibling_number}" "${SOURCE_ISSUE_TYPE}"
done
