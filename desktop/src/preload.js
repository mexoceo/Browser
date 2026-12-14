const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('mexo', {
  setBlocking: (enabled) => ipcRenderer.send('mexo:set-blocking', enabled),
  blockedCount: () => ipcRenderer.invoke('mexo:blocked-count'),
  openExternal: (url) => ipcRenderer.send('mexo:open-external', url),
  newPrivateWindow: () => ipcRenderer.send('mexo:new-private-window'),
  about: () => ipcRenderer.send('mexo:about'),
  onCommand: (handler) => {
    for (const channel of ['mexo:new-tab', 'mexo:close-tab', 'mexo:find',
      'mexo:reload', 'mexo:focus-address', 'mexo:open-tab']) {
      ipcRenderer.on(channel, (_e, arg) => handler(channel, arg));
    }
  }
});
