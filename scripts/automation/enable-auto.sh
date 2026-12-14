#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export GLITTER_DATA="${GLITTER_DATA:-$PWD/.tmp}"
mkdir -p "$GLITTER_DATA/auto" "$HOME/Library/LaunchAgents"
umask 077
label=app.organizedglitter.dev-phone
plist="$HOME/Library/LaunchAgents/$label.plist"
python3 - "$label" "$plist" <<'PY'
import os,sys,plistlib,shutil
from pathlib import Path
root = Path.cwd()
keys = ['OG_WEB_ROOT','GLITTER_DATA','GLITTER_DEVICE','GLITTER_DEV_URL','DEVELOPMENT_TEAM','PATH']
env = {key: os.environ[key] for key in keys}
env['GIT_TERMINAL_PROMPT'] = '0'
for name in ('node','npm','pnpm','process-gate','tailscale','git','xcrun'):
    if not shutil.which(name):
        raise SystemExit('Missing ' + name)
for key in ('OG_WEB_ROOT','GLITTER_DATA'):
    if not Path(env[key]).is_absolute():
        raise SystemExit('Use an absolute path for ' + key)
log = str(Path(env['GLITTER_DATA'])/'auto/service.log')
with open(sys.argv[2],'wb') as f:
    plistlib.dump(dict(Label=sys.argv[1], ProgramArguments=[sys.executable,str(root/'scripts/automation/auto-phone.py')],
        WorkingDirectory=str(root), RunAtLoad=True, StartInterval=120,
        EnvironmentVariables=env, StandardOutPath=log, StandardErrorPath=log),f)
PY
plutil -lint "$plist"
launchctl bootstrap "gui/$(id -u)" "$plist"
