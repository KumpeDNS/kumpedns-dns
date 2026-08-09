#!/bin/sh
# After private-suffixes.lua changes, restart dnsdist so dofile picks up new rules.
# Use --supervised so dnsdist stays in the foreground (default daemonize leaves
# background $! dead immediately and this entrypoint would crash-loop).
set -eu

FILE="${DNSDIST_SUFFIXES_FILE:-/var/lib/kumpedns/routing/private-suffixes.lua}"
VIEW_FILE="${DNSDIST_VIEW_OVERRIDES_FILE:-/var/lib/kumpedns/routing/view-overrides.lua}"
POLL_SEC="${ROUTING_RELOAD_POLL_SEC:-2}"
CONFIG="${DNSDIST_CONFIG:-/etc/dnsdist/dnsdist.conf}"
FLAG_DIR="${ROUTING_RELOAD_FLAG_DIR:-/tmp}"
RELOAD_FLAG="${FLAG_DIR}/kumpedns-dnsdist-reload"
MAIN_PID=""

checksum() {
  if [ -f "$1" ]; then
    cksum "$1" | awk '{print $1" "$2}'
  else
    echo "missing"
  fi
}

routing_fingerprint() {
  # Recycle when either hosted-suffix or split-horizon file changes.
  echo "$(checksum "$FILE")|$(checksum "$VIEW_FILE")"
}

start_dnsdist() {
  dnsdist --supervised --config "$CONFIG" &
  MAIN_PID=$!
  echo "kumpedns-routing: dnsdist started pid=${MAIN_PID}"
  sleep 1
  if ! kill -0 "$MAIN_PID" 2>/dev/null; then
    echo "kumpedns-routing: dnsdist failed to stay running" >&2
    MAIN_PID=""
    return 1
  fi
  return 0
}

file_watch_loop() {
  last=$(routing_fingerprint)
  while true; do
    cur=$(routing_fingerprint)
    if [ "$cur" != "$last" ]; then
      echo "kumpedns-routing: routing lua changed — recycling dnsdist"
      : >"${RELOAD_FLAG}"
      last=$cur
      if [ -n "${MAIN_PID:-}" ]; then
        # MAIN_PID is only visible in the parent; signal by name.
        pkill -TERM -f "dnsdist --supervised" 2>/dev/null || true
      fi
    fi
    sleep "$POLL_SEC"
  done
}

rm -f "${RELOAD_FLAG}"
file_watch_loop &
WATCH_PID=$!

while true; do
  if ! start_dnsdist; then
    sleep 2
    continue
  fi
  set +e
  wait "$MAIN_PID"
  status=$?
  set -e
  MAIN_PID=""
  if [ -f "${RELOAD_FLAG}" ]; then
    rm -f "${RELOAD_FLAG}"
    echo "kumpedns-routing: restarting dnsdist after config change"
    continue
  fi
  echo "kumpedns-routing: dnsdist exited status=${status}" >&2
  kill "$WATCH_PID" 2>/dev/null || true
  exit "${status:-1}"
done
