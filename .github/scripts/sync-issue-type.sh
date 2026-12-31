#!/usr/bin/env bash
# Copy a GitHub issue type by name. Type IDs differ across repositories, so
# callers match on the type name (Feature, Bug, Task) rather than the node id.

issue_type_name_from_json() {
  printf '%s' "$1" | jq -r '.type.name // empty'
}

sync_issue_type() {
  local slug="$1"
  local number="$2"
  local source_type="$3"
  local target_json target_type

  target_json="$(gh api "repos/${slug}/issues/${number}")"
  target_type="$(issue_type_name_from_json "${target_json}")"
  if [ "${source_type}" = "${target_type}" ]; then
    return 0
  fi

  if [ "${DRY_RUN:-0}" = "1" ]; then
    if [ -n "${source_type}" ]; then
      echo "DRY_RUN: would set type ${source_type} on ${slug}#${number}"
    else
      echo "DRY_RUN: would remove type on ${slug}#${number}"
    fi
    return 0
  fi

  if [ -n "${source_type}" ]; then
    gh issue edit "${number}" --repo "${slug}" --type "${source_type}" >/dev/null
  else
    gh issue edit "${number}" --repo "${slug}" --remove-type >/dev/null
  fi
}
