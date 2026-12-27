# Installation

Mexo Browser binaries for Linux, Windows and macOS are built by GitHub
Actions from this repository (workflow: `.github/workflows/mexo-browser.yml`)
and published as workflow artifacts named `mexo-browser-<platform>`.
Each artifact contains `mexo-browser` and `mexo-browser-worker` — keep both
files in the same folder.

The Android APK (arm64) is built by the same workflow as the
`mexo-browser-android-apk` artifact.

To build from source instead, see the README in the repository root.
