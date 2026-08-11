#!/usr/bin/env bash
# Unit tests for pdns/auth/templates.d/role.j2 (no Docker required).
# Ensures primary control plane can host Slave zones (AXFR from external masters).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
TEMPLATE="${ROOT}/pdns/auth/templates.d/role.j2"

fail=0
assert_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*) echo "ok: ${msg}" ;;
    *)
      echo "FAIL: ${msg} (missing '${needle}' in:" >&2
      printf '%s\n' "${hay}" >&2
      echo ")" >&2
      fail=1
      ;;
  esac
}

assert_not_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*)
      echo "FAIL: ${msg} (unexpected '${needle}')" >&2
      fail=1
      ;;
    *) echo "ok: ${msg}" ;;
  esac
}

if [ ! -f "${TEMPLATE}" ]; then
  echo "FAIL: missing ${TEMPLATE}" >&2
  exit 1
fi

render_role() {
  local role="$1"
  # Minimal Jinja2 subset for this template (if/else/endif + one env var).
  python3 - "$TEMPLATE" "$role" <<'PY'
import sys
from pathlib import Path

path, role = sys.argv[1], sys.argv[2]
text = Path(path).read_text()
# Strip Jinja comments if any; evaluate {% if KUMPEDNS_NODE_ROLE == 'secondary' %}
if "{% if KUMPEDNS_NODE_ROLE == 'secondary' %}" not in text:
    raise SystemExit("unexpected role.j2 structure")
before, rest = text.split("{% if KUMPEDNS_NODE_ROLE == 'secondary' %}", 1)
if_branch, rest = rest.split("{% else %}", 1)
else_branch, _ = rest.split("{% endif %}", 1)
body = if_branch if role == "secondary" else else_branch
# Drop blank-only noise for assertions
print("\n".join(line for line in body.splitlines() if line.strip()))
PY
}

primary_out="$(render_role primary)"
assert_contains "${primary_out}" "primary=yes" "primary role sets primary=yes"
assert_contains "${primary_out}" "secondary=yes" "primary role sets secondary=yes (Slave/AXFR)"

secondary_out="$(render_role secondary)"
assert_contains "${secondary_out}" "secondary=yes" "edge secondary sets secondary=yes"
assert_not_contains "${secondary_out}" "primary=yes" "edge secondary does not set primary=yes"

if [ "${fail}" -ne 0 ]; then
  echo "pdns role template tests failed" >&2
  exit 1
fi
echo "All pdns role template tests passed."
