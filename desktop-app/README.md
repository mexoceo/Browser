# Mexo Browser — desktop app

**Created by Mexo** — Developer: https://t.me/mexopro

Windowed PC app for Mexo Browser. It is a native egui window (no
WebView): on launch it spawns the sibling engine binary
(`mexo-browser[.exe] serve`) on a free localhost port, connects over
CDP, shows the engine's screencast frames, and forwards mouse, scroll
and keyboard input — the same logic as the Android shell in
`../android-app/`. Closing the window kills the engine.

- `src/main.rs` — the whole app (CDP client included, no websocket dep).
- `installer/MexoBrowser.iss` — Inno Setup script producing
  `Mexo-Browser-Setup.exe` (per-user install, Start Menu + Desktop
  shortcuts, uninstaller).
- `WORKFLOW-STEPS.md` — GitHub Actions job to add (by Mexo, via the
  GitHub website) to build the installer on `windows-latest`.
- `README-INSTALL.md` — end-user install instructions, also shipped
  inside the installer.

Build locally (engine binary must sit next to the app, or set
`MEXO_ENGINE=/path/to/mexo-browser`):

```bash
cargo build --release   # binary: target/release/MexoBrowser
```
