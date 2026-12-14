// Mexo Browser desktop (Windows / macOS) - Electron main process.
// The rendering engine is Chromium (bundled with Electron).
const { app, BrowserWindow, Menu, session, shell, ipcMain, dialog } = require('electron');
const path = require('path');

const DEVELOPER_TELEGRAM = 'https://t.me/mexopro';

// Small built-in tracker / ad host list (Bare-inspired privacy defaults).
// The renderer can turn blocking on or off; the setting is sent over IPC.
const BLOCKED_HOSTS = [
  'doubleclick.net', 'googlesyndication.com', 'googleadservices.com',
  'google-analytics.com', 'googletagmanager.com', 'facebook.net',
  'connect.facebook.net', 'ads.twitter.com', 'analytics.twitter.com',
  'amazon-adsystem.com', 'adservice.google.com', 'pagead2.googlesyndication.com',
  'scorecardresearch.com', 'quantserve.com', 'criteo.com', 'taboola.com',
  'outbrain.com', 'adnxs.com', 'rubiconproject.com', 'pubmatic.com',
  'openx.net', 'smartadserver.com', 'yieldmo.com', 'sharethrough.com'
];
let blockingEnabled = true;
let blockedCount = 0;

function isBlocked(url) {
  try {
    const host = new URL(url).hostname;
    return BLOCKED_HOSTS.some((h) => host === h || host.endsWith('.' + h));
  } catch (_) {
    return false;
  }
}

function installBlocker(ses) {
  ses.webRequest.onBeforeRequest((details, callback) => {
    if (blockingEnabled && isBlocked(details.url)) {
      blockedCount += 1;
      callback({ cancel: true });
    } else {
      callback({});
    }
  });
}

function createWindow(privateWindow) {
  const win = new BrowserWindow({
    width: 1280,
    height: 820,
    minWidth: 720,
    minHeight: 480,
    title: privateWindow ? 'Mexo Browser - Private' : 'Mexo Browser',
    backgroundColor: '#111318',
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      webviewTag: true,
      partition: privateWindow ? 'mexo-private' : undefined
    }
  });

  win.loadFile(path.join(__dirname, 'index.html'), {
    query: privateWindow ? { private: '1' } : {}
  });

  // Links that try to open a new window from the shell UI go to a new tab.
  win.webContents.setWindowOpenHandler(({ url }) => {
    win.webContents.send('mexo:open-tab', url);
    return { action: 'deny' };
  });

  return win;
}

function buildMenu() {
  const template = [
    {
      label: 'Mexo Browser',
      submenu: [
        { label: 'About Mexo Browser', click: () => showAbout() },
        { label: 'Developer on Telegram', click: () => shell.openExternal(DEVELOPER_TELEGRAM) },
        { type: 'separator' },
        { role: 'quit' }
      ]
    },
    {
      label: 'File',
      submenu: [
        { label: 'New Tab', accelerator: 'CmdOrCtrl+T', click: (_, w) => w && w.webContents.send('mexo:new-tab') },
        { label: 'New Private Window', accelerator: 'CmdOrCtrl+Shift+N', click: () => createWindow(true) },
        { label: 'Close Tab', accelerator: 'CmdOrCtrl+W', click: (_, w) => w && w.webContents.send('mexo:close-tab') }
      ]
    },
    {
      label: 'Edit',
      submenu: [
        { role: 'undo' }, { role: 'redo' }, { type: 'separator' },
        { role: 'cut' }, { role: 'copy' }, { role: 'paste' }, { role: 'selectAll' },
        { type: 'separator' },
        { label: 'Find in Page', accelerator: 'CmdOrCtrl+F', click: (_, w) => w && w.webContents.send('mexo:find') }
      ]
    },
    {
      label: 'View',
      submenu: [
        { label: 'Reload', accelerator: 'CmdOrCtrl+R', click: (_, w) => w && w.webContents.send('mexo:reload') },
        { label: 'Focus Address Bar', accelerator: 'CmdOrCtrl+L', click: (_, w) => w && w.webContents.send('mexo:focus-address') },
        { type: 'separator' },
        { role: 'togglefullscreen' }
      ]
    }
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

function showAbout() {
  dialog.showMessageBox({
    type: 'info',
    title: 'About Mexo Browser',
    message: 'Mexo Browser 1.0.0',
    detail: 'Fast, private browsing for Android, Windows and macOS.\n\n' +
      'Developer: Mexo\nTelegram: ' + DEVELOPER_TELEGRAM + '\n\n' +
      'Built on the Chromium engine. Privacy defaults inspired by Bare Browser.'
  });
}

app.whenReady().then(() => {
  installBlocker(session.defaultSession);
  installBlocker(session.fromPartition('mexo-private'));

  // Downloads go to the system Downloads folder with a save dialog.
  for (const ses of [session.defaultSession, session.fromPartition('mexo-private')]) {
    ses.on('will-download', (_event, item) => {
      item.setSavePath(path.join(app.getPath('downloads'), item.getFilename()));
    });
  }

  buildMenu();
  createWindow(false);

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow(false);
  });
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});

ipcMain.on('mexo:set-blocking', (_e, enabled) => { blockingEnabled = !!enabled; });
ipcMain.handle('mexo:blocked-count', () => blockedCount);
ipcMain.on('mexo:open-external', (_e, url) => { shell.openExternal(url); });
ipcMain.on('mexo:new-private-window', () => createWindow(true));
ipcMain.on('mexo:about', () => showAbout());
