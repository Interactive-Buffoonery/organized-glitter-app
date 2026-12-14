#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
npm ci --ignore-scripts
(
  cd "${OG_WEB_ROOT:?Missing isolated web source}"
  HUSKY=0 pnpm install --frozen-lockfile --ignore-scripts
  pnpm typecheck
)
bash scripts/build/phone.sh
