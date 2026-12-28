# GitHub Actions steps for the Windows installer

**Created by Mexo** — Developer: https://t.me/mexopro

The workflow file (`.github/workflows/mexo-browser.yml`) can only be
edited by Mexo himself through the GitHub website (the GitHub App used
for code pushes cannot change workflow files). Add the job below to that
file, next to the existing PC/Android jobs. It builds the windowed app,
stages it with the engine binaries, compiles the Inno Setup installer,
and uploads **`Mexo-Browser-Setup.exe`** as the
`mexo-browser-windows-setup` artifact.

```yaml
  windows-setup:
    name: Windows installer (Setup.exe)
    runs-on: windows-latest
    timeout-minutes: 60
    steps:
      - uses: actions/checkout@v4

      - name: Install Rust
        uses: dtolnay/rust-toolchain@stable

      - name: Decode fonts
        shell: bash
        run: bash scripts/decode-fonts.sh

      - name: Build engine (Windows)
        run: cargo build --release -p obscura-cli --bins --features render

      - name: Build windowed app
        working-directory: desktop-app
        run: cargo build --release

      - name: Stage installer files
        shell: pwsh
        run: |
          New-Item -ItemType Directory -Force desktop-app/installer/stage | Out-Null
          Copy-Item desktop-app/target/release/MexoBrowser.exe desktop-app/installer/stage/
          Copy-Item target/release/mexo-browser.exe desktop-app/installer/stage/
          Copy-Item target/release/mexo-browser-worker.exe desktop-app/installer/stage/

      - name: Install Inno Setup
        run: choco install innosetup --no-progress -y

      - name: Build installer
        working-directory: desktop-app
        run: '& "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" installer\MexoBrowser.iss'

      - name: Upload installer
        uses: actions/upload-artifact@v4
        with:
          name: mexo-browser-windows-setup
          path: desktop-app/installer/Output/Mexo-Browser-Setup.exe
          if-no-files-found: error
```

Notes:

- After the run finishes, download the `mexo-browser-windows-setup`
  artifact from the Actions run page, unzip it, and share
  `Mexo-Browser-Setup.exe`. Anyone can double-click it to install —
  no terminal needed.
- The installer is unsigned, so Windows SmartScreen shows
  "Windows protected your PC" on first run: **More info → Run anyway**.
  Removing that warning needs a paid code-signing certificate.
- `desktop-app/` is a standalone Cargo package (empty `[workspace]`
  table), so building it does not change the engine workspace.
- Expected size: the engine binaries are large (~60 MB zipped in the
  current PC artifact), so the Setup.exe will be roughly that size.
