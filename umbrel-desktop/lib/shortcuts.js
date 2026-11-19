// Builds real, standalone macOS .app bundles for Umbrel apps.
// Each shortcut is an APFS clone (near-zero disk cost) of this app with its own
// name, bundle id and icon, plus a shortcut.json telling it which Umbrel app to open.
const { BrowserWindow } = require('electron');
const { execFile } = require('child_process');
const path = require('path');
const fs = require('fs');
const os = require('os');

const run = (cmd, args) =>
  new Promise((resolve, reject) =>
    execFile(cmd, args, (err, stdout, stderr) =>
      err ? reject(new Error(`${cmd} failed: ${stderr || err.message}`)) : resolve(stdout)
    )
  );

// Draw a macOS-style rounded "squircle" tile with the app's icon on it.
async function composeIcon(iconPath, name, outPath) {
  const w = new BrowserWindow({ show: false });
  await w.loadURL('about:blank');
  const data = iconPath && fs.existsSync(iconPath)
    ? 'data:image/png;base64,' + fs.readFileSync(iconPath).toString('base64')
    : '';
  const letter = (name || '?').trim().charAt(0).toUpperCase();
  const out = await w.webContents.executeJavaScript(`new Promise(async (resolve) => {
    const c = document.createElement('canvas'); c.width = c.height = 1024;
    const x = c.getContext('2d');
    const m = 100, s = 824;
    x.save();
    x.shadowColor = 'rgba(0,0,0,.35)'; x.shadowBlur = 30; x.shadowOffsetY = 14;
    x.beginPath(); x.roundRect(m, m, s, s, 185);
    const g = x.createLinearGradient(0, m, 0, m + s);
    g.addColorStop(0, '#2c3556'); g.addColorStop(1, '#0e1322');
    x.fillStyle = g; x.fill(); x.restore();
    x.save(); x.beginPath(); x.roundRect(m, m, s, s, 185); x.clip();
    const gl = x.createLinearGradient(0, m, 0, m + s / 2);
    gl.addColorStop(0, 'rgba(255,255,255,.18)'); gl.addColorStop(1, 'rgba(255,255,255,0)');
    x.fillStyle = gl; x.fillRect(m, m, s, s / 2); x.restore();
    const src = ${JSON.stringify(data)};
    if (src) {
      const i = new Image(); i.src = src; await i.decode();
      const k = 520 / Math.max(i.width, i.height);
      const iw = i.width * k, ih = i.height * k;
      x.drawImage(i, 512 - iw / 2, 512 - ih / 2, iw, ih);
    } else {
      x.fillStyle = '#fff'; x.font = '600 460px -apple-system, Helvetica';
      x.textAlign = 'center'; x.textBaseline = 'middle';
      x.fillText(${JSON.stringify(letter)}, 512, 540);
    }
    resolve(c.toDataURL('image/png'));
  })`);
  w.destroy();
  fs.writeFileSync(outPath, Buffer.from(out.split(',')[1], 'base64'));
}

async function makeIcns(png, out) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'umbrel-ico-'));
  const set = path.join(dir, 'i.iconset');
  fs.mkdirSync(set);
  const sizes = [
    [16, '16x16'], [32, '16x16@2x'], [32, '32x32'], [64, '32x32@2x'],
    [128, '128x128'], [256, '128x128@2x'], [256, '256x256'], [512, '256x256@2x'],
    [512, '512x512'], [1024, '512x512@2x'],
  ];
  for (const [s, n] of sizes) {
    await run('/usr/bin/sips', ['-z', String(s), String(s), png, '--out', path.join(set, `icon_${n}.png`)]);
  }
  await run('/usr/bin/iconutil', ['-c', 'icns', set, '-o', out]);
  fs.rmSync(dir, { recursive: true, force: true });
}

async function create({ id, name, url, iconPath }) {
  if (process.platform !== 'darwin') throw new Error('Shortcuts can only be created on macOS.');
  const src = path.resolve(process.execPath, '..', '..', '..');
  if (!src.endsWith('.app')) {
    throw new Error('Run the packaged Umbrel Desktop.app (npm run dist) to create shortcuts.');
  }

  const safe = (name || id).replace(/[\/:*?"<>|]/g, '').trim() || id;
  const destDir = path.join(os.homedir(), 'Applications');
  fs.mkdirSync(destDir, { recursive: true });
  const dest = path.join(destDir, `${safe}.app`);
  fs.rmSync(dest, { recursive: true, force: true });

  try { await run('/bin/cp', ['-cR', src, dest]); }   // APFS clone: instant, no extra disk
  catch { await run('/bin/cp', ['-R', src, dest]); }

  const plist = path.join(dest, 'Contents', 'Info.plist');
  const set = (k, v) => run('/usr/bin/plutil', ['-replace', k, '-string', v, plist]);
  await set('CFBundleName', safe);
  await set('CFBundleDisplayName', safe);
  await set('CFBundleIdentifier', 'com.joolay.umbreldesktop.app.' + id.replace(/[^a-zA-Z0-9]/g, '-'));

  const res = path.join(dest, 'Contents', 'Resources');
  const tile = path.join(os.tmpdir(), `umbrel-tile-${id}.png`);
  await composeIcon(iconPath, safe, tile);
  await makeIcns(tile, path.join(res, 'shortcut.icns'));
  fs.rmSync(tile, { force: true });
  await set('CFBundleIconFile', 'shortcut.icns');

  fs.writeFileSync(path.join(res, 'shortcut.json'), JSON.stringify({ id, name: safe, url }, null, 2));

  await run('/usr/bin/xattr', ['-cr', dest]);
  await run('/usr/bin/codesign', ['--force', '--deep', '--sign', '-', dest]); // ad-hoc re-sign
  return dest;
}

module.exports = { create };
