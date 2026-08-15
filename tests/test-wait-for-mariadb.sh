#!/usr/bin/env bash
# Unit tests for scripts/wait-for-mariadb-lib.sh (no Docker required).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
LIB="${ROOT}/scripts/wait-for-mariadb-lib.sh"
# shellcheck source=../scripts/wait-for-mariadb-lib.sh
. "${LIB}"

fail=0

assert_contains() {
  case "$1" in *"$2"*) echo "ok: $3" ;; *)
    echo "FAIL: $3 (missing '$2')" >&2
    fail=1
    ;;
  esac
}

body="$(cat "${LIB}")"
assert_contains "${body}" 'bash -c' "tcp probe uses bash -c (dash has no /dev/tcp)"
assert_contains "${body}" 'tcp_probe' "exposes portable tcp_probe helper"

PORT_FILE="$(mktemp)"
python3 - "$PORT_FILE" <<'PY' &
import socket
import sys
import time

port_file = sys.argv[1]
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0))
port = s.getsockname()[1]
with open(port_file, "w", encoding="utf-8") as fh:
    fh.write(str(port))
s.listen(1)
deadline = time.time() + 20
while time.time() < deadline:
    s.settimeout(1)
    try:
        c, _ = s.accept()
        c.close()
        break
    except TimeoutError:
        pass
    except socket.timeout:
        pass
s.close()
PY
PY_PID=$!

PORT=""
for _ in $(seq 1 100); do
  if [ -s "${PORT_FILE}" ]; then
    PORT="$(cat "${PORT_FILE}")"
    break
  fi
  sleep 0.05
done
rm -f "${PORT_FILE}"

if [ -z "${PORT}" ]; then
  echo "FAIL: could not start test listener" >&2
  kill "${PY_PID}" 2>/dev/null || true
  exit 1
fi

if wait_for_tcp 127.0.0.1 "${PORT}" 5; then
  echo "ok: wait_for_tcp connects to open port"
else
  echo "FAIL: wait_for_tcp should succeed on open port" >&2
  fail=1
fi

# Re-open briefly and prove dash can source the lib (Auth image uses dash as sh).
if command -v dash >/dev/null 2>&1; then
  python3 - "$PORT" <<'PY' &
import socket
import sys
import time
port = int(sys.argv[1])
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(1)
deadline = time.time() + 10
while time.time() < deadline:
    s.settimeout(1)
    try:
        c, _ = s.accept()
        c.close()
        break
    except (TimeoutError, socket.timeout):
        pass
s.close()
PY
  DASH_PY=$!
  sleep 0.2
  if dash -c ". '${LIB}'; tcp_probe 127.0.0.1 '${PORT}'"; then
    echo "ok: tcp_probe works when sourced by dash"
  else
    echo "FAIL: tcp_probe must work under dash (pdns entrypoint uses /bin/sh=dash)" >&2
    fail=1
  fi
  wait "${DASH_PY}" 2>/dev/null || true
else
  echo "ok: dash not installed; skip dash probe check"
fi

wait "${PY_PID}" 2>/dev/null || true

if wait_for_tcp 127.0.0.1 1 1; then
  echo "FAIL: wait_for_tcp should fail on closed port" >&2
  fail=1
else
  echo "ok: wait_for_tcp times out on closed port"
fi

if [ "${fail}" -ne 0 ]; then
  echo "wait-for-mariadb tests failed" >&2
  exit 1
fi
echo "All wait-for-mariadb tests passed."
