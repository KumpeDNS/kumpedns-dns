#!/bin/sh
# Poll hosted-zone forward list and run rec_control reload-zones when it changes.
# Shared volume is updated by the KumpeDNS API after zone create/update/delete.
# On secondaries (no API), set KUMPEDNS_SYNC_HOSTED_ZONES=1 to rebuild the list
# from local pdns-auth via the zones API.
set -eu

FILE="${FORWARD_ZONES_FILE:-/var/lib/kumpedns/routing/private-forward-zones.yml}"
POLL_SEC="${ROUTING_RELOAD_POLL_SEC:-2}"
# Optional tiny HTTP hook so the control plane can force an immediate reload:
# POST http://pdns-recursor:8082/reload
RELOAD_HTTP_PORT="${ROUTING_RELOAD_HTTP_PORT:-8082}"
SYNC_HOSTED="${KUMPEDNS_SYNC_HOSTED_ZONES:-0}"
SYNC_SEC="${KUMPEDNS_SYNC_HOSTED_ZONES_INTERVAL_SEC:-30}"
WATCH_SERIALS="${KUMPEDNS_WIPE_CACHE_ON_SERIAL:-1}"
SYNC_SCRIPT="${SYNC_HOSTED_FORWARDS_SCRIPT:-/usr/local/lib/kumpedns/sync_hosted_forwards.py}"
ENSURE_FWD_YML="${ENSURE_FORWARD_ZONES_YML:-/usr/local/lib/kumpedns/ensure-forward-zones-yml-lib.sh}"

# Migrate legacy private-forward-zones.list → YAML when the routing volume is writable.
# Primary mounts routing :ro — ensure must not abort this entrypoint (set -eu).
if [ -f "${ENSURE_FWD_YML}" ]; then
  # shellcheck disable=SC1090
  . "${ENSURE_FWD_YML}"
  ensure_forward_zones_yml "$(dirname "${FILE}")" || true
fi

checksum() {
  if [ -f "$1" ]; then
    # cksum is POSIX; available in PowerDNS images
    cksum "$1" | awk '{print $1" "$2}'
  else
    echo "missing"
  fi
}

reload_forward_zones() {
  if ! rec_control ping >/dev/null 2>&1; then
    return 1
  fi
  echo "kumpedns-routing: reloading forward-zones from ${FILE}"
  rec_control reload-zones || return 1
  return 0
}

wait_for_recursor() {
  i=0
  while [ "$i" -lt 90 ]; do
    if rec_control ping >/dev/null 2>&1; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  echo "kumpedns-routing: warning: recursor control never became ready" >&2
  return 1
}

file_watch_loop() {
  last=""
  wait_for_recursor || true
  # Apply whatever is on volume once at start (file may have been written before we started).
  last=$(checksum "$FILE")
  reload_forward_zones || true
  while true; do
    cur=$(checksum "$FILE")
    if [ "$cur" != "$last" ]; then
      if reload_forward_zones; then
        last=$cur
      fi
    fi
    sleep "$POLL_SEC"
  done
}

http_reload_loop() {
  # Prefer Python when available (official images often have it or we fall back to watcher only).
  if command -v python3 >/dev/null 2>&1; then
    python3 - <<'PY' &
import json
import os
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

port = int(os.environ.get("ROUTING_RELOAD_HTTP_PORT", "8082"))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):  # quieter
        print("kumpedns-routing-http:", fmt % args)

    def do_GET(self):
        if self.path in ("/health", "/"):
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok\n")
            return
        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        path = urlparse(self.path).path.rstrip("/") or "/"
        if path == "/reload":
            try:
                subprocess.run(["rec_control", "ping"], check=True, capture_output=True)
                subprocess.run(["rec_control", "reload-zones"], check=True, capture_output=True)
                body = b"reloaded\n"
                code = 200
            except Exception as exc:  # noqa: BLE001 — surface as 503
                body = f"error: {exc}\n".encode()
                code = 503
            self.send_response(code)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if path == "/flush":
            # Invalidate packet cache so record edits are visible without restart.
            # Body: {"domain":"www.example.com."} or query ?domain=
            length = int(self.headers.get("Content-Length") or "0")
            raw = self.rfile.read(length) if length > 0 else b""
            domain = ""
            if raw:
                try:
                    payload = json.loads(raw.decode("utf-8"))
                    if isinstance(payload, dict):
                        domain = str(payload.get("domain") or "").strip()
                except (json.JSONDecodeError, UnicodeDecodeError):
                    domain = raw.decode("utf-8", errors="replace").strip()
            if not domain:
                qs = parse_qs(urlparse(self.path).query)
                domain = (qs.get("domain") or [""])[0].strip()
            if not domain:
                body = b"missing domain\n"
                self.send_response(400)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            try:
                subprocess.run(["rec_control", "ping"], check=True, capture_output=True)
                # Exact name from API (record edit). Zone-wide AXFR flushes use
                # sync_hosted_forwards wipe-cache with a trailing $ (whole tree).
                name = domain.strip().rstrip(".")
                subprocess.run(
                    ["rec_control", "wipe-cache", name],
                    check=True,
                    capture_output=True,
                )
                body = b"flushed\n"
                code = 200
            except Exception as exc:  # noqa: BLE001
                body = f"error: {exc}\n".encode()
                code = 503
            self.send_response(code)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        self.send_response(404)
        self.end_headers()


print(f"kumpedns-routing: HTTP reload/flush on 0.0.0.0:{port}")
ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
PY
    return
  fi
  echo "kumpedns-routing: python3 unavailable; HTTP reload disabled (file watcher only)" >&2
}

hosted_zone_sync_loop() {
  # Keep forward-zones in sync (secondaries) and wipe packet cache when zone
  # serials change (primary + secondary) so record edits apply without restart.
  case "${SYNC_HOSTED}" in
    1|true|yes|YES|True) do_sync=1 ;;
    *) do_sync=0 ;;
  esac
  # Serial-watch alone can be enabled without rewriting forward-zones.
  case "${WATCH_SERIALS:-1}" in
    0|false|no|NO|False) do_watch=0 ;;
    *) do_watch=1 ;;
  esac
  if [ "${do_sync}" = "0" ] && [ "${do_watch}" = "0" ]; then
    return 0
  fi
  if [ ! -f "${SYNC_SCRIPT}" ]; then
    echo "kumpedns-routing: ${SYNC_SCRIPT} missing; hosted-zone sync disabled" >&2
    return 0
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "kumpedns-routing: python3 missing; cannot sync hosted zones" >&2
    return 0
  fi
  if [ -z "${PDNS_API_KEY:-}" ]; then
    echo "kumpedns-routing: PDNS_API_KEY unset; hosted-zone / serial sync disabled" >&2
    return 0
  fi
  echo "kumpedns-routing: hosted forward-zones/sync serial-watch every ${SYNC_SEC}s (sync=${do_sync} wipe=${WATCH_SERIALS:-1})"
  # When only watching serials still run the script: it still writes forwards if SYNC enabled.
  # Primary: set KUMPEDNS_SYNC_HOSTED_ZONES=0 but keep PDNS_API_KEY + script for wipe-only —
  # still writes forwards which is OK if volume backend-owned (write may fail RO).
  while true; do
    if [ "${do_sync}" = "1" ] || [ "${do_watch}" = "1" ]; then
      # Writable routing dir preferred for zone-serials.json state.
      python3 "${SYNC_SCRIPT}" || true
    fi
    sleep "${SYNC_SEC}"
  done
}

file_watch_loop &
http_reload_loop
hosted_zone_sync_loop &

# Recursor 5.4+ fatals if forward_zones_file is missing. Prefer the shared volume
# path; if the mount is still empty/RO, fall back to a baked-in empty YAML via a
# temp config so the process can start (routing-init/backend should fill the volume).
CONFIG_DIR="${PDNS_RECURSOR_CONFIG_DIR:-/etc/powerdns}"
if [ ! -f "${FILE}" ]; then
  echo "kumpedns-routing: ${FILE} missing after ensure; preparing fallback" >&2
  if [ -w "$(dirname "${FILE}")" ] 2>/dev/null; then
    printf '%s\n' '[]' > "${FILE}" || true
  fi
fi
if [ ! -f "${FILE}" ]; then
  EMPTY_FWD="${EMPTY_FORWARD_ZONES_YML:-/etc/powerdns/empty-forward-zones.yml}"
  TMP_CFG="$(mktemp -d /tmp/kumpedns-recursor.XXXXXX)"
  # Keep settings but point forward_zones_file at the always-present empty list.
  sed "s|^[[:space:]]*forward_zones_file:.*|  forward_zones_file: ${EMPTY_FWD}|" \
    "${CONFIG_DIR}/recursor.yml" > "${TMP_CFG}/recursor.yml"
  echo "kumpedns-routing: using empty forward-zones fallback (${EMPTY_FWD}); recreate routing-init" >&2
  CONFIG_DIR="${TMP_CFG}"
fi

# Upstream image starts the recursor as the main process; pass through any args.
if [ "$#" -gt 0 ]; then
  exec "$@"
fi
if command -v pdns_recursor >/dev/null 2>&1; then
  exec pdns_recursor --config-dir="${CONFIG_DIR}"
fi
# Fallback name used by some packages
exec pdns-recursor --config-dir="${CONFIG_DIR}"
