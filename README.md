# Mexo Browser

**Fast, private browsing for Android, Windows and macOS — by Mexo.**

Developer on Telegram: [@mexopro](https://t.me/mexopro)

## Download

Get the latest build from the [Releases page](https://github.com/mexoceo/Browser/releases):

| Platform | File |
| --- | --- |
| Android | `Mexo-Browser-Android.apk` |
| Windows | `Mexo-Browser-1.0.0-win-x64.exe` (installer) or the portable `.exe` |
| macOS | `Mexo-Browser-1.0.0-mac-arm64.dmg` / `.zip` |

> Windows and macOS builds are not code-signed yet, so Windows SmartScreen
> ("More info" → "Run anyway") and macOS Gatekeeper (right-click → "Open")
> will ask once before the first launch. This is normal for a new indie app.

## Features

- Tabs with a clean start page and shortcuts
- Private browsing (Android incognito tabs, desktop private window)
- Built-in ad and tracker blocking with a blocked counter
- Bookmarks, history and downloads
- Choice of search engine: DuckDuckGo, Google, Bing or Brave
- Desktop/PC mode on Android, find in page and zoom on desktop
- Dark and light themes
- English interface everywhere
- Developer section with the Telegram link inside the app

## How it is built

One repository, three platforms, one GitHub Actions run:

- `android/` — the Android app (Kotlin). Pages render with the phone's
  Chromium-based WebView engine.
- `desktop/` — the Windows and macOS app (Electron). Pages render with the
  Chromium engine bundled by Electron.
- `.github/workflows/build-all.yml` — builds the Android APK, the Windows
  installer and the macOS app together on every push, and publishes them to
  GitHub Releases when a version tag (for example `v1.0.0`) is pushed.

Mexo Browser is **not** a full Chromium fork: the complete Chromium source
needs 100 GB+ of disk to build and cannot be built on free GitHub Actions
runners. Instead, Mexo Browser uses the Chromium engine that already ships
with Android WebView and Electron, with privacy defaults inspired by
[Bare Browser](https://github.com/BareBrowser/bare-browser). That is what
makes a real, downloadable release possible for everyone.

## Build it yourself

Android:

```bash
cd android
base64 -d signing/release.keystore.b64 > release.keystore
gradle assembleRelease
```

Desktop:

```bash
cd desktop
npm install
npm start            # run it
npm run dist:win     # Windows installer (on Windows)
npm run dist:mac     # macOS app (on macOS)
```

## Credits

- [Chromium](https://www.chromium.org/) — the browser engine (BSD-style license)
- [Bare Browser](https://github.com/BareBrowser/bare-browser) — privacy inspiration (BSD-3-Clause)
- [Electron](https://www.electronjs.org/) — desktop runtime (MIT)

Chromium is a trademark of Google LLC. Mexo Browser is independent of Google
and the Chromium project.

## Developer

Made by **Mexo** — [t.me/mexopro](https://t.me/mexopro)
