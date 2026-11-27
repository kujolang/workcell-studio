#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p "$ROOT/../.workcell-host-tmp"
DATA_ROOT="$(mktemp -d "$ROOT/../.workcell-host-tmp/studio-webmcp.XXXXXX")"
cleanup() {
  status=$?
  for pid in "${CHROME_PID:-}" "${SERVER_PID:-}"; do
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  done
  if [ "$status" -ne 0 ]; then
    cat "$DATA_ROOT/server.log" "$DATA_ROOT/chrome.log" >&2 || true
  fi
  rm -rf "$DATA_ROOT"
  return "$status"
}
trap cleanup EXIT
CHROME_BIN="${CHROME_BIN:-google-chrome}"
STUDIO_PORT="${STUDIO_WEBMCP_PORT:-4183}"
STUDIO_URL="http://127.0.0.1:$STUDIO_PORT"
"$CHROME_BIN" --version
STUDIO_DATA_ROOT="$DATA_ROOT/data" PORT="$STUDIO_PORT" node src/server/main.js >"$DATA_ROOT/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do
  if curl -fsS --max-time 12 "$STUDIO_URL/api/ready" >/dev/null 2>&1; then break; fi
  sleep 0.2
done
curl -fsS --max-time 12 "$STUDIO_URL/api/ready" >/dev/null
"$CHROME_BIN" --headless --no-first-run --no-default-browser-check \
  --enable-features=WebMCP,WebMCPTesting,DevToolsWebMCPSupport \
  --remote-debugging-address=127.0.0.1 --remote-debugging-port=0 --user-data-dir="$DATA_ROOT/chrome" \
  "$STUDIO_URL/" >"$DATA_ROOT/chrome.log" 2>&1 &
CHROME_PID=$!
ENDPOINT=
for _ in $(seq 1 300); do
  if ! kill -0 "$CHROME_PID" 2>/dev/null; then
    echo "Chrome exited before its debugging endpoint was ready" >&2
    exit 1
  fi
  if [[ -s "$DATA_ROOT/chrome/DevToolsActivePort" ]] && IFS= read -r CHROME_PORT <"$DATA_ROOT/chrome/DevToolsActivePort" &&
    [[ "$CHROME_PORT" =~ ^[0-9]+$ ]]; then
    ENDPOINT="$(curl -fsS --max-time 2 "http://127.0.0.1:$CHROME_PORT/json/list" 2>/dev/null |
      jq -er --arg url "$STUDIO_URL/" '[.[] | select(.type == "page" and .url == $url)] | first | .webSocketDebuggerUrl // empty' || true)"
    if [[ -n "$ENDPOINT" ]]; then break; fi
  fi
  sleep 0.2
done
[[ -n "$ENDPOINT" ]] || { echo "Chrome did not expose the Studio page before the deadline" >&2; exit 1; }
timeout 240 npm run webmcp:smoke -- "$ENDPOINT"
