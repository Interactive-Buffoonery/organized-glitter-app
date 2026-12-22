"""One serialized poll of the private device build and delivery queue."""
import datetime
import fcntl
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
DATA = Path(os.environ.get('GLITTER_DATA', ROOT / '.tmp'))
QUEUE = DATA / 'auto'
APP = QUEUE / 'DerivedData/Build/Products/Debug-iphoneos/App.app'
WEB = Path(os.environ['OG_WEB_ROOT'])
ORIGIN = 'https://github.com/Interactive-Buffoonery/organized-glitter-web.git'
STATE = QUEUE / 'status.json'
APP_ORIGIN = ORIGIN.replace('-web.git', '-app.git')
DEVICES = list(dict.fromkeys(map(str.strip, os.environ['GLITTER_DEVICE'].split(','))))
ENDPOINT = os.environ['GLITTER_DEV_URL']
if not all(DEVICES) or not ENDPOINT.startswith('https://') or not DATA.is_absolute():
    raise ValueError('Check private device configuration')
PRODUCTION = ENDPOINT == 'https://data.organizedglitter.app'
DISPLAY_NAME = 'OG Dev' if PRODUCTION else 'Glitter Dev'
BUNDLE_ID = 'com.interactivebuffoonery.' + ('organizedglitter' if PRODUCTION else 'ogpreview')
QUEUE.mkdir(mode=0o700, parents=True, exist_ok=True)
os.chdir(ROOT)
os.umask(0o077)
lock = (QUEUE / 'lock').open('a')
try:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    raise SystemExit
state = json.loads(STATE.read_text()) if STATE.exists() else {}


def update(stage, **changes):
    state.update(changes, stage=stage, updated=datetime.datetime.now().astimezone().isoformat())
    tmp = STATE.with_suffix('.new')
    tmp.write_text(json.dumps(state, indent=2) + '\n')
    tmp.replace(STATE)


def notify(message):
    subprocess.run(['osascript', '-e', 'display notification "' + message +
                    '" with title "' + DISPLAY_NAME + '"'], timeout=10, check=False)


def output(*args):
    return subprocess.check_output(args, text=True, timeout=45).strip()


def revision(repo, origin):
    git = ['git', '-C', repo]
    if output(*git, 'remote', 'get-url', 'origin') != origin:
        raise ValueError('Unexpected repository origin')
    output(*git, 'fetch', '--quiet', '--no-tags', 'origin', 'refs/heads/dev:refs/remotes/origin/dev')
    sha = output(*git, 'rev-parse', '--verify', 'refs/remotes/origin/dev^{commit}')
    return sha


def latest():
    return revision(WEB, ORIGIN) + '-' + revision(ROOT, APP_ORIGIN)


def stamp(target):
    return '-'.join(part[:12] for part in target.split('-'))


def build(target):
    with tempfile.TemporaryDirectory(prefix='glitter-dev-', dir='/private/tmp') as folder, \
            (QUEUE / 'build.log').open('w') as log:
        def run(*args, **kwargs):
            subprocess.run(args, check=True, stdout=log, stderr=subprocess.STDOUT, **kwargs)
        for name, repo, commit in zip(('web', 'app'), (WEB, ROOT), target.split('-'), strict=True):
            source = Path(folder) / name
            source.mkdir()
            archive = Path(folder) / (name + '.tar')
            run('git', '-C', repo, 'archive', '-o', archive, commit)
            run('tar', '-xf', archive, '-C', source)
        env = dict(os.environ, OG_WEB_ROOT=str(Path(folder) / 'web'),
                   GLITTER_DATA=str(DATA), GLITTER_REVISION=stamp(target))
        run('process-gate', 'bash', 'scripts/automation/build.sh', env=env, cwd=Path(folder) / 'app')


def verify(target):
    output('codesign', '--verify', '--deep', '--strict', APP)
    for key, expected in [('CFBundleDisplayName', DISPLAY_NAME),
                          ('CFBundleIdentifier', BUNDLE_ID)]:
        if output('plutil', '-extract', key, 'raw', APP / 'Info.plist') != expected:
            raise ValueError('Unexpected app package')
    output('grep', '-qlF', ENDPOINT, *(APP / 'public/assets').glob('*.js'))
    if PRODUCTION:
        output('grep', '-qlF', 'glitterLogin', *(APP / 'public/assets').glob('*.js'))
        entitlements = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', APP],
                                               stderr=subprocess.DEVNULL)
        if b'webcredentials:data.organizedglitter.app' not in entitlements:
            raise ValueError('Missing OAuth association')
    styles = b''.join(path.read_bytes() for path in (APP / 'public/assets').glob('*.css'))
    if not all(selector in styles for selector in (b'.flex{', b'.items-center{', b'.sr-only{', b'.size-10{')):
        raise ValueError('Missing layout utilities')
    if not any(stamp(target).encode() in binary.read_bytes() for binary in [APP / 'App', *APP.glob('*.debug.dylib')]):
        raise ValueError('Missing feedback build revision')


def poll():
    target = latest()
    delivered = state.setdefault('delivered', {})
    pending = [device for device in DEVICES if delivered.get(device) != target]
    if not pending:
        if state.get('stage') != 'installed':
            update('installed', target=target)
        return
    if state.get('ready') != target or not APP.exists():
        if state.get('failed') == target and time.time() < state.get('retry', 0):
            return
        update('building', target=target, ready=None)
        try:
            build(target)
            verify(target)
        except Exception as err:
            first = state.get('failed') != target
            delay = 90 if getattr(err, 'returncode', None) == 75 else 1800
            update('build failed', failed=target, retry=time.time() + delay)
            if first and delay > 90:
                notify('Build ' + stamp(target) + ' failed. See the build log.')
            raise
        update('ready', ready=target, failed=None)
        if latest() != target:
            update('superseded')
            return
    verify(target)
    with (QUEUE / 'install.log').open('w') as log:
        for device in pending:
            if (QUEUE / 'paused').exists():
                break
            update('installing', target=target)
            try:
                subprocess.run(['xcrun', 'devicectl', 'device', 'install', 'app', '--device', device,
                                '--timeout', '90', APP], stdout=log, stderr=subprocess.STDOUT,
                               timeout=110, check=True)
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                continue
            delivered[device] = target
            update('installing')
            notify('Installed ' + stamp(target) + ' on a paired device.')
    if all(delivered.get(device) == target for device in DEVICES):
        update('installed')
        return
    first = state.get('waiting') != target
    update('waiting for device', waiting=target)
    if first:
        notify('Update queued. Keep paired devices nearby and unlocked.')


if __name__ == '__main__' and not (QUEUE / 'paused').exists():
    poll()
