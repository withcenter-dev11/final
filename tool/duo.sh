#!/bin/bash
# Launch a local multiplayer Gun Arena session from one terminal:
#   1. starts the server on ws://localhost:8080 (reuses one that's already running)
#   2. builds the macOS client (incremental debug build; skip with --no-build)
#   3. opens two client instances (change with -n <count>)
#
# Usage:
#   tool/duo.sh                # server + 2 clients
#   tool/duo.sh -n 3           # server + 3 clients
#   tool/duo.sh --no-build     # skip the flutter build, launch the existing app
#
# If this script started the server it stays in the foreground tailing
# tmp/server.log — Ctrl+C stops the server. Client windows are closed manually.
set -euo pipefail

cd "$(dirname "$0")/.."

PORT=8080
CLIENTS=2
BUILD=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-build) BUILD=0 ;;
    -n) CLIENTS="${2:?usage: tool/duo.sh [--no-build] [-n <clients>]}"; shift ;;
    *) echo "usage: tool/duo.sh [--no-build] [-n <clients>]" >&2; exit 1 ;;
  esac
  shift
done

APP="build/macos/Build/Products/Debug/gun_arena.app"

server_up() { lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; }

SERVER_PID=""
if server_up; then
  echo "==> server already listening on :$PORT — reusing it"
else
  mkdir -p tmp
  echo "==> starting server (log: tmp/server.log)"
  dart run bin/server.dart >tmp/server.log 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 60); do
    server_up && break
    kill -0 "$SERVER_PID" 2>/dev/null || { echo "server exited — see tmp/server.log" >&2; exit 1; }
    sleep 0.25
  done
  server_up || { echo "server never opened :$PORT — see tmp/server.log" >&2; kill "$SERVER_PID" 2>/dev/null; exit 1; }
fi

if [[ $BUILD -eq 1 || ! -d "$APP" ]]; then
  echo "==> building macOS client (debug, incremental)"
  flutter build macos --debug
fi

echo "==> launching $CLIENTS clients"
for i in $(seq 1 "$CLIENTS"); do
  open -n "$APP"
  sleep 1
done
echo "==> done — in each lobby keep ws://localhost:$PORT and hit DEPLOY."

if [[ -n "$SERVER_PID" ]]; then
  echo "==> server running (pid $SERVER_PID) — Ctrl+C here stops it."
  trap 'kill "$SERVER_PID" 2>/dev/null; exit 0' INT TERM
  tail -f tmp/server.log
fi
