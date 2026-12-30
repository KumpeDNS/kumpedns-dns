#!/usr/bin/env bash
# Parse the DNS tracker number from a linked issue body marker.
# Safe to source. Uses '#' as the sed delimiter because repo names contain '/'.

parse_source_issue_number() {
  local body="$1"
  local source_repo="${2:-${SOURCE_REPO:-KumpeDNS/kumpedns-dns}}"
  if [[ "${body}" =~ synced-from:\ ${source_repo}#([0-9]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
}
