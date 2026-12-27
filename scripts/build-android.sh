#!/usr/bin/env bash
# Build the Mexo Browser engine for Android (arm64) and stage it into the
# Android app as jniLibs .so files (executable binaries Android will extract).
#
# Requirements: Rust (rustup), Android NDK (ANDROID_NDK_HOME set),
# JDK 17 + Android SDK for the APK step.
#
# NOTE on V8: the `v8` crate (via deno_core) does not publish a prebuilt
# static library for aarch64-linux-android, so the engine build needs
# V8_FROM_SOURCE=1, which compiles V8 from C++ source. That is a long,
# memory-heavy build (use a big machine / GitHub Actions). Without it the
# build stops in the v8 build script when it tries to download the
# (nonexistent) Android prebuilt archive.
set -euo pipefail
cd "$(dirname "$0")/.."

bash scripts/decode-fonts.sh

: "${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME to your Android NDK directory}"
API=26
TARGET=aarch64-linux-android
case "$(uname -s)" in
  Linux)  HOST_TAG=linux-x86_64 ;;
  Darwin) HOST_TAG=darwin-x86_64 ;;
  *) echo "Unsupported host OS"; exit 1 ;;
esac
TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG/bin"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$TOOLCHAIN/${TARGET}${API}-clang"
export CC_aarch64_linux_android="$TOOLCHAIN/${TARGET}${API}-clang"
export CXX_aarch64_linux_android="$TOOLCHAIN/${TARGET}${API}-clang++"
export AR_aarch64_linux_android="$TOOLCHAIN/llvm-ar"
export RANLIB_aarch64_linux_android="$TOOLCHAIN/llvm-ranlib"

rustup target add "$TARGET"

# V8 from source for Android. NOTE: do NOT disable i18n here
# (v8_enable_i18n_support=false broke the inspector protocol
# generation in CI).
export V8_FROM_SOURCE="${V8_FROM_SOURCE:-1}"

# The crates.io v8 package excludes third_party/icu/android/ and
# third_party/icu/common/icudtl.dat (its Cargo.toml `exclude` list),
# but the ICU GN rules copy android/icudtl.dat for Android targets,
# so the build dies on the missing file. The same package does ship
# flutter_desktop/icudtl.dat (same little-endian ICU data format,
# trimmed locales). Seed it into the excluded locations before
# building. Registry sources are read-only, so chmod first.
cargo fetch --locked 2>/dev/null || cargo fetch
for icu in "$HOME"/.cargo/registry/src/*/v8-*/third_party/icu; do
  [ -f "$icu/flutter_desktop/icudtl.dat" ] || continue
  chmod -R u+w "$icu" 2>/dev/null || true
  mkdir -p "$icu/android" "$icu/common"
  cp -f "$icu/flutter_desktop/icudtl.dat" "$icu/android/icudtl.dat"
  cp -f "$icu/flutter_desktop/icudtl.dat" "$icu/common/icudtl.dat"
  echo "Seeded icudtl.dat into $icu/android and $icu/common"
done

# Render ON (screenshots/screencast), stealth + WebGL OFF for Android.
cargo build --release -j "${CARGO_BUILD_JOBS:-2}" \
  -p obscura-cli --bins --features render --target "$TARGET"

OUT="android-app/app/src/main/jniLibs/arm64-v8a"
mkdir -p "$OUT"
cp "target/$TARGET/release/mexo-browser" "$OUT/libmexo-browser.so"
cp "target/$TARGET/release/mexo-browser-worker" "$OUT/libmexo-browser-worker.so"
chmod +x "$OUT"/*.so
echo "Engine staged in $OUT"
echo "Now build the APK: cd android-app && ./gradlew assembleDebug"
