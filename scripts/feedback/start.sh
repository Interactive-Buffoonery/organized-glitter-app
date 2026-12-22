#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
export GLITTER_DATA="${GLITTER_DATA:-$PWD/.tmp}"
tailscale=/Applications/Tailscale.app/Contents/MacOS/tailscale
if lsof -nP -iTCP:18174 -sTCP:LISTEN >/dev/null || "$tailscale" serve status | grep -q ':8443'; then
  echo 'Feedback port already in use. Leave the existing listener alone.'
  exit 1
fi
"$HOME/.t3/bin/t3" thread show "$(cat "$GLITTER_DATA/relay/thread")" --messages 1 --json |
  node -e 'const fs=require("fs");const d=JSON.parse(fs.readFileSync(0));if(d.error || d.thread?.threadId !== fs.readFileSync(process.env.GLITTER_DATA+"/relay/thread","utf8").trim()) process.exit(1)'
node scripts/feedback/relay.mjs &
receiver=$!
cleanup() {
  kill "$receiver" 2>/dev/null || true
  if [ -n "${proxy:-}" ]; then kill "$proxy" 2>/dev/null || true; fi
}
trap cleanup EXIT
trap 'exit 0' INT TERM HUP
for _ in {1..50}; do
  if lsof -nP -a -p "$receiver" -iTCP:18174 -sTCP:LISTEN >/dev/null; then break; fi
  sleep 0.1
done
lsof -nP -a -p "$receiver" -iTCP:18174 -sTCP:LISTEN >/dev/null
"$tailscale" serve --https=8443 http://127.0.0.1:18174 &
proxy=$!
while kill -0 "$receiver" && kill -0 "$proxy"; do sleep 3; done
