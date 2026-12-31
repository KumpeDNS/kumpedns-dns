#!/usr/bin/env bash
# Unit tests for pdns/auth/templates.d/kumpedns.j2 (no Docker required).
# Trusted notification proxies accept NOTIFY without being AXFR masters.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
TEMPLATE="${ROOT}/pdns/auth/templates.d/kumpedns.j2"

fail=0
assert_contains() {
  local hay="$1" needle="$2" msg="$3"
  case "${hay}" in
    *"${needle}"*) echo "ok: ${msg}" ;;
    *)
      echo "FAIL: ${msg} (missing '${needle}')" >&2
      printf '%s\n' "${hay}" >&2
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

render_kumpedns() {
  local allow_axfr="${1:-}"
  local trusted_notify="${2:-}"
  python3 - "$TEMPLATE" "$allow_axfr" "$trusted_notify" <<'PY'
import re
import sys
from pathlib import Path

path, allow_axfr, trusted = sys.argv[1], sys.argv[2], sys.argv[3]
text = Path(path).read_text()
# Minimal Jinja: {{ VAR or 'default' }}, {% if VAR %}...{% endif %}
env = {
    "GMYSQL_PASSWORD": "pdns",
    "PDNS_API_KEY": "changeme",
    "KUMPEDNS_CATALOG_ZONE": "catalog.example.",
    "KUMPEDNS_ALLOW_AXFR_IPS": allow_axfr,
    "KUMPEDNS_TRUSTED_NOTIFICATION_PROXY": trusted,
}

def replace_expr(m: re.Match[str]) -> str:
    expr = m.group(1).strip()
    # VAR or 'literal'  / VAR or OTHER or 'literal'
    parts = [p.strip() for p in re.split(r"\s+or\s+", expr)]
    for part in parts:
        if (part.startswith("'") and part.endswith("'")) or (
            part.startswith('"') and part.endswith('"')
        ):
            return part[1:-1]
        if part in env and env[part]:
            return str(env[part])
    return ""

text = re.sub(r"\{\{\s*([^}]+)\s*\}\}", replace_expr, text)

def eval_if_blocks(src: str) -> str:
    out = []
    i = 0
    while True:
        start = src.find("{% if ", i)
        if start < 0:
            out.append(src[i:])
            break
        out.append(src[i:start])
        end_cond = src.find("%}", start)
        cond = src[start + 6 : end_cond].strip()
        body_start = end_cond + 2
        endif = src.find("{% endif %}", body_start)
        body = src[body_start:endif]
        # truthy if env var non-empty
        var = cond.split()[0]
        if env.get(var):
            out.append(body)
        i = endif + len("{% endif %}")
    return "".join(out)

print(eval_if_blocks(text))
PY
}

base="$(render_kumpedns "" "")"
assert_contains "${base}" "allow-notify-from=10.0.0.0/8" "default allow-notify-from includes private nets"
assert_contains "${base}" "trusted-notification-proxy=172.28.53.13" \
  "dnsdist is always a trusted notification proxy"
assert_contains "${base}" "zone-cache-refresh-interval=5" \
  "short zone-cache refresh recovers after empty fill when MariaDB was down"
assert_contains "${base}" "views=yes" "views require zone cache (cannot set interval 0)"
assert_contains "${base}" "dname-processing=yes" \
  "DNAME substitution and CNAME synthesis are enabled"

with_proxy="$(render_kumpedns "" "203.0.113.50,198.51.100.0/24")"
assert_contains "${with_proxy}" "trusted-notification-proxy=172.28.53.13,203.0.113.50,198.51.100.0/24" \
  "extra proxies append after dnsdist"
assert_contains "${with_proxy}" "198.51.100.0/24" \
  "trusted proxy ranges also appear in allow-notify-from"

if [ "${fail}" -ne 0 ]; then
  echo "pdns kumpedns template tests failed" >&2
  exit 1
fi
echo "All pdns kumpedns template tests passed."
