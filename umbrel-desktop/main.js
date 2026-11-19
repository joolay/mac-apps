const { app, BrowserWindow, Menu, ipcMain, shell, net, nativeImage } = require('electron');
const path = require('path');
const fs = require('fs');
const shortcuts = require('./lib/shortcuts');

// ---------- Mode: main launcher, or a generated single-app shortcut ----------
let shortcutInfo = null;
try {
  shortcutInfo = JSON.parse(fs.readFileSync(path.join(process.resourcesPath, 'shortcut.json'), 'utf8'));
} catch { /* normal launcher mode */ }

const appData = app.getPath('appData');
const baseDir = path.join(appData, 'Umbrel Desktop');
if (shortcutInfo) {
  app.setName(shortcutInfo.name);
  // Separate profile per shortcut so several can run at once
  app.setPath('userData', path.join(baseDir, 'Shortcuts', shortcutInfo.id));
}
const cfgFile = path.join(baseDir, 'config.json');
const iconsDir = path.join(baseDir, 'icons');

// ---------- Config (shared by launcher; saved outside the app so updates never reset it) ----------
function load() {
  const d = { server: '', fullscreen: false, apps: [] };
  try { return { ...d, ...JSON.parse(fs.readFileSync(cfgFile, 'utf8')) }; } catch { return d; }
}
function save(cfg) {
  fs.mkdirSync(baseDir, { recursive: true });
  fs.writeFileSync(cfgFile, JSON.stringify(cfg, null, 2));
}
function normaliseUrl(u) {
  u = String(u || '').trim();
  if (!u) return '';
  if (!/^https?:\/\//i.test(u)) u = 'http://' + u;
  return u.replace(/\/+$/, '');
}
const slug = (u) => {
  const x = new URL(u);
  return (x.hostname + (x.port ? '-' + x.port : '')).replace(/[^a-z0-9]+/gi, '-').toLowerCase();
};
const broadcast = () => BrowserWindow.getAllWindows().forEach((w) => w.webContents.send('state:changed'));

let mainWin = null;
let managerWin = null;
const appWins = new Map();

// ---------- Window helpers ----------
function hook(win, baseHost, { sameWindow }) {
  win.webContents.setWindowOpenHandler(({ url }) => {
    try {
      const u = new URL(url);
      if (!/^https?:$/.test(u.protocol)) return { action: 'deny' };
      if (u.hostname === baseHost) {
        if (sameWindow) win.loadURL(url); else openAppWindow(url);
      } else shell.openExternal(url);
    } catch { /* ignore */ }
    return { action: 'deny' };
  });
  win.webContents.on('did-fail-load', (_e, code, desc, failedUrl, isMain) => {
    if (!isMain || code === -3) return;
    win.loadFile(path.join(__dirname, 'renderer', 'offline.html'), { query: { url: failedUrl, err: desc } });
  });
}

function createMain() {
  const cfg = load();
  mainWin = new BrowserWindow({
    width: 1280, height: 820, minWidth: 800, minHeight: 500,
    backgroundColor: '#0b0f1a', fullscreen: !!cfg.fullscreen, fullscreenable: true,
    webPreferences: { contextIsolation: true, preload: path.join(__dirname, 'preload.js') },
  });
  mainWin.on('closed', () => { mainWin = null; });
  if (!cfg.server) return openManager(true);
  hook(mainWin, new URL(cfg.server).hostname, { sameWindow: false });
  mainWin.loadURL(cfg.server);
}

function createShortcutWindow() {
  const w = new BrowserWindow({
    width: 1200, height: 800, minWidth: 600, minHeight: 400, title: shortcutInfo.name,
    backgroundColor: '#0b0f1a', fullscreenable: true,
  });
  hook(w, new URL(shortcutInfo.url).hostname, { sameWindow: true });
  w.loadURL(shortcutInfo.url);
  mainWin = w;
}

function openManager(setup = false) {
  if (managerWin) { managerWin.focus(); return; }
  managerWin = new BrowserWindow({
    width: 880, height: 640, minWidth: 700, minHeight: 500, title: 'Umbrel Desktop',
    titleBarStyle: 'hiddenInset', backgroundColor: '#0b0f1a',
    webPreferences: { contextIsolation: true, preload: path.join(__dirname, 'preload.js') },
  });
  managerWin.loadFile(path.join(__dirname, 'renderer', 'launcher.html'), { query: { setup: setup ? '1' : '' } });
  managerWin.on('closed', () => { managerWin = null; if (!mainWin && !shortcutInfo && !load().server) app.quit(); });
}

// ---------- Umbrel app windows + icon discovery ----------
async function probe(wc) {
  return wc.executeJavaScript(`(() => {
    const l = [...document.querySelectorAll('link[rel*="icon"]')].map(e => ({
      h: e.href, s: parseInt(((e.sizes && e.sizes[0]) || '0').split('x')[0]) || 0, a: /apple/.test(e.rel) }));
    l.sort((x, y) => (y.a - x.a) || (y.s - x.s));
    return { title: document.title, icon: (l[0] && l[0].h) || location.origin + '/favicon.ico' };
  })()`);
}

async function saveIcon(iconUrl, id) {
  try {
    const res = await net.fetch(iconUrl, { signal: AbortSignal.timeout(6000) });
    if (!res.ok) return null;
    const img = nativeImage.createFromBuffer(Buffer.from(await res.arrayBuffer()));
    if (img.isEmpty()) return null;
    fs.mkdirSync(iconsDir, { recursive: true });
    const p = path.join(iconsDir, id + '.png');
    fs.writeFileSync(p, img.toPNG());
    return p;
  } catch { return null; }
}

function openAppWindow(url) {
  const id = slug(url);
  if (appWins.has(id)) { appWins.get(id).focus(); return; }
  const w = new BrowserWindow({
    width: 1200, height: 800, minWidth: 600, minHeight: 400,
    backgroundColor: '#0b0f1a', fullscreenable: true,
  });
  appWins.set(id, w);
  w.on('closed', () => appWins.delete(id));
  hook(w, new URL(url).hostname, { sameWindow: true });
  w.loadURL(url);
  w.webContents.once('did-finish-load', async () => {
    try {
      const cfg = load();
      if (cfg.apps.find((a) => a.id === id)) return;
      const info = await probe(w.webContents);
      const icon = await saveIcon(info.icon, id);
      cfg.apps.push({ id, name: (info.title || id).split(/[|–—-]/)[0].trim() || id, url: new URL(url).origin + '/', icon });
      save(cfg); broadcast();
    } catch { /* discovery is best-effort */ }
  });
}

// ---------- IPC ----------
ipcMain.handle('state:get', () => ({ cfg: load(), isMac: process.platform === 'darwin', packaged: app.isPackaged }));

ipcMain.handle('server:test', async (_e, url) => {
  try {
    const res = await net.fetch(normaliseUrl(url), { signal: AbortSignal.timeout(6000) });
    return { ok: res.status < 500 };
  } catch (e) { return { ok: false, error: e.message }; }
});

ipcMain.handle('server:save', (_e, url) => {
  const cfg = load();
  cfg.server = normaliseUrl(url);
  save(cfg);
  if (mainWin) { mainWin.close(); }
  createMain();
  broadcast();
  if (managerWin && cfg.server) managerWin.loadFile(path.join(__dirname, 'renderer', 'launcher.html'));
  return true;
});

ipcMain.handle('app:open', (_e, id) => {
  const a = load().apps.find((x) => x.id === id);
  if (a) openAppWindow(a.url);
});

ipcMain.handle('app:add', async (_e, { name, url }) => {
  const cfg = load();
  const u = normaliseUrl(url);
  const id = slug(u);
  if (!cfg.apps.find((a) => a.id === id)) {
    cfg.apps.push({ id, name: name || id, url: u + '/', icon: null });
    save(cfg); broadcast();
  }
  return id;
});

ipcMain.handle('app:remove', (_e, id) => {
  const cfg = load();
  cfg.apps = cfg.apps.filter((a) => a.id !== id);
  save(cfg); broadcast();
});

ipcMain.handle('app:shortcut', async (_e, id) => {
  const a = load().apps.find((x) => x.id === id);
  if (!a) throw new Error('Unknown app');
  const dest = await shortcuts.create({ id: a.id, name: a.name, url: a.url, iconPath: a.icon });
  shell.showItemInFolder(dest);
  return dest;
});

ipcMain.handle('settings:fullscreen', (_e, v) => {
  const cfg = load(); cfg.fullscreen = !!v; save(cfg);
});
ipcMain.handle('window:fullscreen', () => {
  const w = BrowserWindow.getFocusedWindow() || mainWin;
  if (w) w.setFullScreen(!w.isFullScreen());
});

// ---------- Menu ----------
function buildMenu() {
  const cfg = load();
  const tpl = [
    { label: app.name, submenu: [
      { role: 'about' }, { type: 'separator' },
      ...(shortcutInfo ? [] : [
        { label: 'Manage Apps & Shortcuts…', accelerator: 'Cmd+Shift+A', click: () => openManager() },
        { label: 'Change Server…', click: () => openManager(true) },
        { label: 'Launch in Fullscreen', type: 'checkbox', checked: !!cfg.fullscreen,
          click: (i) => { const c = load(); c.fullscreen = i.checked; save(c); } },
        { type: 'separator' },
      ]),
      { role: 'hide' }, { role: 'hideOthers' }, { role: 'unhide' }, { type: 'separator' }, { role: 'quit' },
    ] },
    { role: 'editMenu' },
    { label: 'View', submenu: [
      { role: 'reload' }, { role: 'forceReload' }, { type: 'separator' },
      { label: 'Back', accelerator: 'Cmd+[', click: () => BrowserWindow.getFocusedWindow()?.webContents.goBack() },
      { label: 'Forward', accelerator: 'Cmd+]', click: () => BrowserWindow.getFocusedWindow()?.webContents.goForward() },
      { type: 'separator' },
      { role: 'resetZoom' }, { role: 'zoomIn' }, { role: 'zoomOut' }, { type: 'separator' },
      { role: 'togglefullscreen' },
    ] },
    { role: 'windowMenu' },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(tpl));
}

// ---------- Lifecycle ----------
if (!shortcutInfo && !app.requestSingleInstanceLock()) app.quit();

app.whenReady().then(() => {
  buildMenu();
  shortcutInfo ? createShortcutWindow() : createMain();
});
app.on('activate', () => {
  if (BrowserWindow.getAllWindows().length === 0) shortcutInfo ? createShortcutWindow() : createMain();
});
app.on('window-all-closed', () => app.quit());
