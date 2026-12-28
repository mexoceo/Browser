# Mexo Browser for Windows

**Created by Mexo** — Developer: https://t.me/mexopro

Mexo Browser is a browser for PC and Android, built by Mexo on the
open-source [Obscura](https://github.com/h4ckf0r0day/obscura) browser
engine (Apache-2.0, see `LICENSE` and `NOTICE`).

## Install on Windows (no terminal needed)

1. Download **`Mexo-Browser-Setup.exe`**.
2. Double-click it to start the installer.
3. Windows may show a blue **"Windows protected your PC"** (SmartScreen)
   warning. This is because the installer is not digitally signed yet —
   it does not mean the file is harmful. Click **More info**, then
   **Run anyway**.
4. Click through the installer (Next → Install → Finish). No admin
   password is needed; it installs for your user account only.
5. Open **Mexo Browser** from the Desktop shortcut or the Start Menu.
   Type a web address or search in the bar at the top and press Enter.

To remove it later: Windows **Settings → Apps → Mexo Browser →
Uninstall**.

## Notes

- The app window is `MexoBrowser.exe`. It starts the browser engine
  (`mexo-browser.exe`) by itself in the background — you never need a
  terminal or command line. Keep all three `.exe` files in the same
  folder; do not move or rename them separately.
- Closing the Mexo Browser window also stops the engine.
- Your browsing data is stored in `%LOCALAPPDATA%\MexoBrowser\storage`.
