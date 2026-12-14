#!/bin/bash
set -eu
cd "${OG_WEB_ROOT:?Point OG_WEB_ROOT at the disposable web worktree}"
if lsof -nP -iTCP:18173 -sTCP:LISTEN >/dev/null; then
  echo "Port 18173 is already in use" >&2
  exit 1
fi
export LOCAL_POCKETBASE_URL=http://127.0.0.1:18173
export LOCAL_POCKETBASE_ALLOWED_ORIGINS=capacitor://localhost
export LOCAL_POCKETBASE_TEST_USER_EMAIL=preview@example.test
exec node scripts/bootstrap-local-pocketbase.mjs --seed-examples
