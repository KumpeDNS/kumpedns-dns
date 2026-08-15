#!/usr/bin/env bash
# Unit tests for ensure-forward-zones-yml-lib.sh (busybox-compatible).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
# shellcheck source=../scripts/ensure-forward-zones-yml-lib.sh
. "${ROOT}/scripts/ensure-forward-zones-yml-lib.sh"

fail=0
assert_eq() {
  local got="$1" want="$2" msg="$3"
  if [ "${got}" = "${want}" ]; then
    echo "ok: ${msg}"
  else
    echo "FAIL: ${msg}" >&2
    echo "  got:  ${got}" >&2
    echo "  want: ${want}" >&2
    fail=1
  fi
}

assert_file_contains() {
  local path="$1" needle="$2" msg="$3"
  if grep -q -- "${needle}" "${path}"; then
    echo "ok: ${msg}"
  else
    echo "FAIL: ${msg} (missing '${needle}' in ${path})" >&2
    cat "${path}" >&2 || true
    fail=1
  fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

# Fresh dir → empty YAML list
ensure_forward_zones_yml "${TMP}/a"
assert_file_contains "${TMP}/a/private-forward-zones.yml" '^\[\]$' "creates empty YAML when nothing exists"

# Legacy list migrates
mkdir -p "${TMP}/b"
cat > "${TMP}/b/private-forward-zones.list" <<'EOF'
# comment
example.com=172.28.53.11:5300
private.test=172.28.53.11:5300
EOF
ensure_forward_zones_yml "${TMP}/b"
assert_file_contains "${TMP}/b/private-forward-zones.yml" '- zone: example.com' "migrates example.com"
assert_file_contains "${TMP}/b/private-forward-zones.yml" '- zone: private.test' "migrates private.test"
assert_file_contains "${TMP}/b/private-forward-zones.yml" '172.28.53.11:5300' "keeps forwarder target"

# Existing YAML with zones is left alone (even if list also present)
mkdir -p "${TMP}/c"
printf '%s\n' '- zone: keep.me' '  forwarders:' '    - 10.0.0.1:53' > "${TMP}/c/private-forward-zones.yml"
printf '%s\n' 'other.com=1.2.3.4' > "${TMP}/c/private-forward-zones.list"
ensure_forward_zones_yml "${TMP}/c"
assert_file_contains "${TMP}/c/private-forward-zones.yml" 'keep.me' "does not overwrite existing YAML zones"
if grep -q 'other.com' "${TMP}/c/private-forward-zones.yml"; then
  echo "FAIL: should not merge list into existing YAML" >&2
  fail=1
else
  echo "ok: leaves existing YAML alone when list also present"
fi

# Empty [] YAML + legacy list → migrate (fixes bad first-boot init)
mkdir -p "${TMP}/d"
printf '%s\n' '[]' > "${TMP}/d/private-forward-zones.yml"
printf '%s\n' 'fix.example=172.28.53.11:5300' > "${TMP}/d/private-forward-zones.list"
ensure_forward_zones_yml "${TMP}/d"
assert_file_contains "${TMP}/d/private-forward-zones.yml" '- zone: fix.example' \
  "upgrades empty [] YAML from legacy list"

# Read-only routing dir (primary compose) must not fail
mkdir -p "${TMP}/e"
printf '%s\n' '[]' > "${TMP}/e/private-forward-zones.yml"
printf '%s\n' 'ro.example=172.28.53.11:5300' > "${TMP}/e/private-forward-zones.list"
chmod a-w "${TMP}/e"
ensure_forward_zones_yml "${TMP}/e"
assert_eq "$(grep -c 'ro.example' "${TMP}/e/private-forward-zones.yml" || true)" "0" \
  "skips migrate on read-only routing dir"
chmod u+w "${TMP}/e"

if [ "${fail}" -ne 0 ]; then
  echo "ensure-forward-zones-yml tests failed" >&2
  exit 1
fi
echo "All ensure-forward-zones-yml tests passed."
