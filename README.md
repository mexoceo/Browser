# Mexo Browser

**Created by Mexo** — Developer: https://t.me/mexopro

Mexo Browser is a lightweight browser for PC and Android, built by Mexo on
the open-source [Obscura](https://github.com/h4ckf0r0day/obscura) browser
engine (Apache-2.0, see `LICENSE` and `NOTICE`). The engine is written in
Rust, runs JavaScript through V8, renders pages itself (no Chromium, no
Android WebView), and speaks the Chrome DevTools Protocol (CDP), so
Puppeteer/Playwright-style automation works against it.

## PC version

Two binaries:

- `mexo-browser` — the browser: fetch pages, serve a CDP endpoint,
  screenshots, PDF, MCP server.
- `mexo-browser-worker` — helper process used by parallel scraping.
  Keep it next to `mexo-browser`.

```bash
# Fetch a page and print its title/text/html
mexo-browser fetch https://example.com --dump text

# Screenshot (render build)
mexo-browser fetch https://example.com --screenshot page.png

# Serve a CDP endpoint for Puppeteer / Playwright
mexo-browser serve --port 9222
```

Build from source (Rust required):

```bash
./scripts/decode-fonts.sh   # fonts are stored as .b64 text in this repo
cargo build --release -p obscura-cli --bins --features render
# binaries: target/release/mexo-browser and mexo-browser-worker
```

Linux, Windows and macOS binaries are built by GitHub Actions
(`.github/workflows/mexo-browser.yml`).

## Android version

`android-app/` is a fresh Android app (package `com.mexo.browser`) written
for this engine. It bundles the same Rust engine cross-compiled for
`aarch64-linux-android`, runs it locally on the phone as a CDP server on
localhost, and shows the rendered page with address bar, back / forward /
reload, tap and scroll forwarding. It does **not** use Android WebView.

Build (needs Rust, Android SDK + NDK, JDK 17):

```bash
./scripts/build-android.sh          # engine -> android-app native lib
cd android-app && ./gradlew assembleDebug   # or use a local Gradle 8.7+
```

## Engine notes

- Internal crates keep their `obscura-*` names from the base engine.
- The 10.6 MB color-emoji font and DejaVu fonts from the base engine
  were dropped to keep the repo and APK small; Liberation is the system
  fallback font and emoji render in fallback style.
- Stealth/TLS-impersonation and WebGL are optional build features
  (`--features stealth`, `--features native-webgl`) and are off in the
  Android build.
- More engine documentation is in `docs/`.

## License

Apache License 2.0 — see `LICENSE` and `NOTICE`. Mexo Browser is a
derivative work of Obscura by h4ckf0r0day and contributors.
