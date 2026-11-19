const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('umbrel', {
  getState: () => ipcRenderer.invoke('state:get'),
  testServer: (url) => ipcRenderer.invoke('server:test', url),
  saveServer: (url) => ipcRenderer.invoke('server:save', url),
  openApp: (id) => ipcRenderer.invoke('app:open', id),
  addApp: (app) => ipcRenderer.invoke('app:add', app),
  removeApp: (id) => ipcRenderer.invoke('app:remove', id),
  createShortcut: (id) => ipcRenderer.invoke('app:shortcut', id),
  setFullscreenOnLaunch: (v) => ipcRenderer.invoke('settings:fullscreen', v),
  toggleFullscreen: () => ipcRenderer.invoke('window:fullscreen'),
  onState: (cb) => ipcRenderer.on('state:changed', () => cb()),
});
