import { app, BrowserWindow, clipboard, dialog, ipcMain, Menu, MenuItem, session } from 'electron';
import { execFile } from 'node:child_process';
import { createRequire } from 'node:module';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { promisify } from 'node:util';
import { origin, isAppUrl } from './origin.mjs';

import { extensions, maxBytes, readPhoto } from './photo-file.mjs';

app.setName('Organized Glitter');
app.setPath('userData', join(app.getPath('appData'), 'Organized Glitter Local'));
const helper = join(import.meta.dirname, '.tmp/Photos');

let picker;
let choosing = false;

async function sourceMenu(window) {
  const canPaste = await clipboard.has('image/png').catch(() => false);
  if (window.isDestroyed() || !window.isFocused()) return null;
  return new Promise(resolve => {
    const menu = new Menu();
    const add = (label, source, enabled = true) =>
      menu.append(new MenuItem({ label, enabled, click: () => resolve(source) }));
    add('Choose File…', 'file');
    add('Paste from Clipboard', 'paste', canPaste);
    if (process.platform === 'darwin') add('Apple Photos…', 'apple');
    menu.popup({ window, callback: () => setImmediate(() => resolve(null)) });
  });
}

async function choosePhoto({ sender, senderFrame }) {
  const window = BrowserWindow.fromWebContents(sender);
  const current = () =>
    senderFrame &&
    !senderFrame.isDestroyed() &&
    !sender.isDestroyed() &&
    senderFrame === sender.mainFrame &&
    isAppUrl(senderFrame.url);
  if (choosing || !window?.isFocused() || !current()) return null;
  choosing = true;
  try {
    const source = await sourceMenu(window);
    if (!source || !current()) return null;
    let photo;
    if (source === 'file') {
      const result = await dialog.showOpenDialog(window, {
        properties: ['openFile'],
        filters: [{ name: 'Images', extensions }],
      });
      if (result.canceled) return null;
      photo = await readPhoto(result.filePaths[0]);
    } else if (source === 'paste') {
      const item = (await clipboard.read()).find(entry => entry.types.includes('image/png'));
      const image = await item?.getType('image/png');
      if (!image?.size || image.size > maxBytes) throw new Error('Invalid photo size');
      const bytes = new Uint8Array(await image.arrayBuffer());
      photo = { name: 'Clipboard.png', type: 'image/png', bytes };
    } else {
      photo = await applePhoto(window);
    }
    return current() ? photo : null;
  } catch {
    if (current())
      await dialog.showMessageBox(window, {
        type: 'error',
        message: 'Could not load this photo',
        detail: 'Try another image under 50 MB.',
      });
    return null;
  } finally {
    choosing = false;
  }
}

async function applePhoto(window) {
  const selection = promisify(execFile)(helper, [], {
    encoding: 'buffer',
    maxBuffer: maxBytes + 128,
  });
  picker = selection.child;
  window.setEnabled(false);
  try {
    const { stdout } = await selection;
    if (!stdout.length) return null;
    const separator = stdout.indexOf(10);
    if (separator < 1 || separator > 64) throw new Error('Invalid image response');
    const type = stdout.toString('ascii', 0, separator);
    return {
      name: 'Photo.' + type.split('/')[1],
      type,
      bytes: stdout.subarray(separator + 1),
    };
  } finally {
    picker = undefined;
    if (!window.isDestroyed()) {
      window.setEnabled(true);
      window.focus();
    }
  }
}

async function start() {
  await app.whenReady();
  process.env.VITE_POCKETBASE_URL = 'http://127.0.0.1:18091';
  const root = resolve(
    process.env.OG_WEB_ROOT || join(import.meta.dirname, '../../organized-glitter-web')
  );
  const web = createRequire(join(root, 'package.json'));
  if (web('./package.json').name !== 'organized-glitter-web') {
    throw new Error('Set OG_WEB_ROOT to your local organized-glitter-web checkout.');
  }
  const { createServer } = await import(pathToFileURL(web.resolve('vite')).href);
  const server = await createServer({
    root,
    server: {
      host: '127.0.0.1',
      port: Number(new URL(origin).port),
      strictPort: true,
      cors: false,
    },
  });
  await server.listen();

  session.defaultSession.setPermissionRequestHandler((_contents, _permission, respond) =>
    respond(false)
  );
  session.defaultSession.setPermissionCheckHandler(() => false);
  ipcMain.handle('choose-photo', choosePhoto);
  const window = new BrowserWindow({
    width: 1320,
    height: 880,
    minWidth: 720,
    minHeight: 540,
    webPreferences: {
      preload: join(import.meta.dirname, 'preload.cjs'),
      nodeIntegration: false,
      contextIsolation: true,
      sandbox: true,
    },
  });
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', (event, url) => {
    if (!isAppUrl(url)) event.preventDefault();
  });
  window.on('closed', () => {
    picker?.kill();
    void server.close().finally(() => app.quit());
  });
  await window.loadURL(origin + '/dashboard');
}

start().catch(error => {
  console.error(error.message);
  app.exit(1);
});
