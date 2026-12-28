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

# --- Pre-flight diagnostics (run #5 failed with an unidentifiable panic;
# print the exact environment so the next log is self-explaining) ---
echo "== build-android pre-flight =="
echo "ANDROID_NDK_HOME=$ANDROID_NDK_HOME"
echo "linker=$CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER"
[ -x "$CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER" ] \
  || { echo "ERROR: NDK clang wrapper not executable: $CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER"; exit 1; }
[ -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG/sysroot" ] \
  || { echo "ERROR: NDK sysroot missing under $ANDROID_NDK_HOME"; exit 1; }
command -v python3 >/dev/null || { echo "ERROR: python3 not on PATH (v8 build script needs it)"; exit 1; }
command -v curl >/dev/null || { echo "ERROR: curl not on PATH (v8 build script needs it)"; exit 1; }
command -v unzip >/dev/null || { echo "ERROR: unzip not on PATH (v8 build script needs it)"; exit 1; }
command -v git >/dev/null || { echo "ERROR: git not on PATH (v8 build script clones android_platform/catapult)"; exit 1; }
echo "python3=$(command -v python3) gn=$(command -v gn || echo absent) ninja=$(command -v ninja || echo absent)"
df -h . | tail -n 1 || true
nproc 2>/dev/null || true

rustup target add "$TARGET"

# V8 from source for Android. NOTE: do NOT disable i18n here
# (v8_enable_i18n_support=false broke the inspector protocol
# generation in CI).
export V8_FROM_SOURCE="${V8_FROM_SOURCE:-1}"
# Full backtrace if any build script panics, so the log names the
# exact call site instead of a bare panic line.
export RUST_BACKTRACE="${RUST_BACKTRACE:-1}"

# The crates.io v8 package excludes third_party/icu/android/ and
# third_party/icu/common/icudtl.dat (its Cargo.toml `exclude` list),
# but the ICU GN rules copy android/icudtl.dat for Android targets,
# so the build dies on the missing file. The same package does ship
# flutter_desktop/icudtl.dat (same little-endian ICU data format,
# trimmed locales). Seed it into the excluded locations before
# building. Registry sources are read-only, so chmod first.
#
# Two more path mismatches in v8 150.4.0's Android support, bridged
# here with symlinks into the registry copy (both verified against
# the crate sources):
#  1. build.rs downloads its own NDK r26c into third_party/android_ndk
#     (skipped if .../bin/aarch64-linux-android24-clang++ already
#     exists there), but the GN config (build/config/android/
#     config.gni) points android_ndk_root at
#     //third_party/android_toolchain/ndk and derives the compile
#     sysroot from it (build/config/sysroot.gni). Nothing in the
#     crate creates android_toolchain/ndk, so Android compiles get a
#     nonexistent --sysroot. Symlink both locations to the real NDK
#     ($ANDROID_NDK_HOME, r27c in CI): build.rs then skips its NDK
#     download and GN's sysroot resolves to a real directory.
#  2. (Seed above.) Fail loudly if no v8 registry copy is found or
#     the seed does not land -- the old loop silently did nothing
#     when the glob matched nothing.
cargo fetch --locked 2>/dev/null || cargo fetch
seeded=0
for v8dir in "$HOME"/.cargo/registry/src/*/v8-*; do
  icu="$v8dir/third_party/icu"
  [ -f "$icu/flutter_desktop/icudtl.dat" ] || continue
  chmod -R u+w "$icu" 2>/dev/null || true
  mkdir -p "$icu/android" "$icu/common"
  cp -f "$icu/flutter_desktop/icudtl.dat" "$icu/android/icudtl.dat"
  cp -f "$icu/flutter_desktop/icudtl.dat" "$icu/common/icudtl.dat"
  src_size=$(wc -c < "$icu/flutter_desktop/icudtl.dat")
  for seeded_file in "$icu/android/icudtl.dat" "$icu/common/icudtl.dat"; do
    [ -f "$seeded_file" ] || { echo "ERROR: seed failed, missing $seeded_file"; exit 1; }
    [ "$(wc -c < "$seeded_file")" = "$src_size" ] \
      || { echo "ERROR: seed size mismatch for $seeded_file"; exit 1; }
  done
  echo "Seeded icudtl.dat ($src_size bytes) into $icu/android and $icu/common"

  tp="$v8dir/third_party"
  chmod u+w "$tp" 2>/dev/null || true
  if [ ! -e "$tp/android_ndk" ]; then
    ln -s "$ANDROID_NDK_HOME" "$tp/android_ndk" \
      && echo "Linked $tp/android_ndk -> $ANDROID_NDK_HOME" \
      || echo "WARNING: could not link $tp/android_ndk (build.rs will download its own NDK)"
  fi
  mkdir -p "$tp/android_toolchain" 2>/dev/null || true
  if [ ! -e "$tp/android_toolchain/ndk" ]; then
    ln -s "$ANDROID_NDK_HOME" "$tp/android_toolchain/ndk" \
      && echo "Linked $tp/android_toolchain/ndk -> $ANDROID_NDK_HOME" \
      || echo "WARNING: could not link $tp/android_toolchain/ndk (GN sysroot path will not resolve)"
  fi
  echo "NDK bridge check:"
  ls -ld "$tp/android_ndk" "$tp/android_toolchain/ndk" 2>&1 || true
  [ -x "$tp/android_ndk/toolchains/llvm/prebuilt/$HOST_TAG/bin/aarch64-linux-android24-clang++" ] \
    && echo "  build.rs NDK probe file present (its r26c download will be skipped)" \
    || echo "  WARNING: build.rs NDK probe file absent; it will download NDK r26c itself"
  [ -d "$tp/android_toolchain/ndk/toolchains/llvm/prebuilt/$HOST_TAG/sysroot" ] \
    && echo "  GN sysroot path resolves" \
    || echo "  WARNING: GN sysroot path does NOT resolve"
  # --- GN-gen blockers in the crates.io v8 package (verified locally
  # 2026-12-28 by running gn gen for aarch64-linux-android) ---
  # 1. build/config/android/BUILD.gn:37 uses ${android_ndk_version},
  #    but nothing in the crate declares it (upstream Chromium does),
  #    so gn gen dies "Undefined identifier". GN_ARGS cannot fix an
  #    undeclared arg; declare it next to android_ndk_root.
  cfg="$v8dir/build/config/android/config.gni"
  chmod u+w "$cfg" 2>/dev/null || true
  if ! grep -q 'android_ndk_version =' "$cfg"; then
    python3 - "$cfg" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
old = '  android_ndk_root = "//third_party/android_toolchain/ndk"'
new = old + '\n  declare_args() {\n    android_ndk_version = "r27c"\n  }'
assert old in s, "android_ndk_root line not found in config.gni"
open(p, 'w').write(s.replace(old, new, 1))
PYEOF
    echo "Declared android_ndk_version in $cfg"
  fi
  # 2. Cargo.toml excludes build/android/ except BUILD.gn files, but
  #    //build/android:python_library targets read .pydeps files at
  #    gn-gen time (pulled in via //v8/tools data_deps). Stub the six
  #    files gn gen reads; they only feed test-runner python targets
  #    that are never built for the engine.
  for pydeps in \
    build/android/pylib/results/presentation/test_results_presentation.pydeps \
    build/android/devil_chromium.pydeps \
    build/android/apk_operations.pydeps \
    build/android/test_runner.pydeps \
    build/android/test_wrapper/logdog_wrapper.pydeps \
    build/android/resource_sizes.pydeps; do
    if [ ! -f "$v8dir/$pydeps" ]; then
      mkdir -p "$(dirname "$v8dir/$pydeps")"
      : > "$v8dir/$pydeps"
      echo "Stubbed missing $pydeps"
    fi
  done
  # 3. Host (x64) toolchain asserts the amd64 Debian sysroot exists
  #    (build/config/sysroot.gni) because use_sysroot=true; build.rs
  #    only installs it for linux-arm64 / android-x64, not android
  #    arm64. Install it the same way build.rs does.
  if [ ! -d "$v8dir/build/linux/debian_bullseye_amd64-sysroot" ]; then
    (cd "$v8dir" && python3 build/linux/sysroot_scripts/install-sysroot.py --arch=amd64)
    echo "Installed amd64 host sysroot"
  fi

  # 4. The crates.io v8 package does not ship
  #    third_party/rust/chromium_crates_io/ at all (upstream
  #    .gitignore excludes the vendored crates), but the GN graph
  #    compiles 51 of those crates for the Temporal/ICU4X support
  #    (957 vendor file inputs in the android arm64 graph, run #8
  #    died on vendor/icu_calendar_data-v2/build.rs). Fetch exactly
  #    that directory at the revision pinned in v8/DEPS
  #    (third_party/rust) via a blob-filtered sparse clone of the
  #    chromium/src/third_party/rust subrepo: ~220 MB, seconds.
  vendor="$v8dir/third_party/rust/chromium_crates_io/vendor"
  if [ ! -f "$vendor/icu_calendar_data-v2/build.rs" ]; then
    rust_rev=$(grep -A1 "'third_party/rust':" "$v8dir/v8/DEPS" \
      | grep -oE "[0-9a-f]{40}" | head -n 1)
    [ -n "$rust_rev" ] || { echo "ERROR: third_party/rust revision not found in $v8dir/v8/DEPS"; exit 1; }
    echo "Seeding chromium_crates_io vendor crates at $rust_rev"
    chmod u+w "$v8dir/third_party/rust" 2>/dev/null || true
    tmp_clone=$(mktemp -d -p "$PWD")  # not /tmp: may be small tmpfs
    git clone --filter=blob:none --sparse --no-checkout \
      https://chromium.googlesource.com/chromium/src/third_party/rust \
      "$tmp_clone/rust"
    git -C "$tmp_clone/rust" sparse-checkout set chromium_crates_io
    git -C "$tmp_clone/rust" checkout -q "$rust_rev"
    rm -rf "$v8dir/third_party/rust/chromium_crates_io"
    mv "$tmp_clone/rust/chromium_crates_io" \
       "$v8dir/third_party/rust/chromium_crates_io"
    rm -rf "$tmp_clone"
  fi
  for seeded_file in \
    "$vendor/icu_calendar_data-v2/build.rs" \
    "$vendor/icu_locale_data-v2/build.rs" \
    "$vendor/cxx-v1/src/cxx.cc" \
    "$vendor/temporal_rs-v0_2/src/lib.rs"; do
    [ -f "$seeded_file" ] \
      || { echo "ERROR: vendor seed failed, missing $seeded_file"; exit 1; }
  done
  echo "Vendor crates present: $(ls "$vendor" | wc -l) crates in $vendor"
  # 5. Bindgen x86-flag filter (run #10: clang diagnosed error
  #    unsupported option '-msse3' for target aarch64-linux-android29).
  #    Host-toolchain x86 flags (build/config/compiler_cpu_abi.gn:58
  #    -msse3, -m64, --target=x86_64-unknown-linux-gnu, -mfpmath=sse,
  #    -march=*, -mno-movbe) must never reach libclang for the arm64
  #    target. Patch build.rs build_binding() filtered_args to drop
  #    them when CARGO_CFG_TARGET_ARCH is not x86/x86_64, and echo the
  #    final args so the next log shows exactly what bindgen received.
  brs="$v8dir/build.rs"
  chmod u+w "$brs" 2>/dev/null || true
  if ! grep -q 'mexo-x86-flag-filter' "$brs"; then
    python3 - "$brs" <<'PYEOF2'
import sys
p = sys.argv[1]
s = open(p).read()
old = """  let filtered_args: Vec<&str> = args
    .iter()
    .filter(|arg| {"""
new = """  // mexo-x86-flag-filter: drop host x86-only flags for non-x86 targets
  let target_arch = env::var("CARGO_CFG_TARGET_ARCH").unwrap_or_default();
  let is_x86_target = target_arch == "x86" || target_arch == "x86_64";
  let filtered_args: Vec<&str> = args
    .iter()
    .filter(|arg| {
      if !is_x86_target
        && (arg.starts_with("-msse")
          || arg.starts_with("-mavx")
          || arg.starts_with("-march=x86")
          || arg.starts_with("-mtune=x86")
          || ***arg == *"-m64"
          || ***arg == *"-m32"
          || arg.starts_with("-mfpmath=")
          || arg.starts_with("-mno-movbe")
          || arg.contains("x86_64-unknown-linux")
          || arg.contains("i386-unknown-linux"))
      {
        eprintln!("bindgen: dropping x86-only flag for {target_arch}: {arg}");
        return false;
      }"""
assert old in s, "filtered_args anchor not found in v8 build.rs"
s = s.replace(old, new, 1)
old2 = """  let bindings = bindgen::Builder::default()"""
new2 = """  eprintln!("bindgen clang_args: {clang_args:?}");
  eprintln!("bindgen filtered_args: {filtered_args:?}");
  let bindings = bindgen::Builder::default()"""
assert old2 in s, "bindgen Builder anchor not found in v8 build.rs"
s = s.replace(old2, new2, 1)
open(p, "w").write(s)
print("patched build.rs x86-flag filter")
PYEOF2
    echo "Patched bindgen x86-flag filter in $brs"
  fi
  # 5b. Run #14: -msse3 STILL reached libclang despite filtered_args
  #     filter + exact BINDGEN_EXTRA_CLANG_ARGS. Source audit: GN args
  #     are only -D defines (get_bindgen_args.py), build.rs clang_args
  #     hardcoded clean, bindgen 0.72 adds only env extra args +
  #     detected -isystem paths. Remaining entry points: clang_args
  #     vec itself, bindgen include-path detection, lowercase
  #     target-specific env variant (bindgen reads
  #     BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android, script only
  #     unset the uppercase form), and clang default config files.
  #     Close all four: retain-filter clang_args too, disable
  #     detect_include_paths, echo raw GN args + env, and
  #     --no-default-config in BINDGEN_EXTRA_CLANG_ARGS below.
  if ! grep -q 'mexo-x86-flag-filter-v2' "$brs"; then
    python3 - "$brs" <<'PYEOF3'
import sys
p = sys.argv[1]
s = open(p).read()
old = """  eprintln!("bindgen clang_args: {clang_args:?}");"""
new = """  // mexo-x86-flag-filter-v2: filter clang_args vec too, echo raw inputs
  let mut clang_args = clang_args;
  if !is_x86_target {
    clang_args.retain(|arg| {
      let drop = arg.starts_with("-msse")
        || arg.starts_with("-mavx")
        || arg.starts_with("-march=x86")
        || arg.starts_with("-mtune=x86")
        || arg == "-m64"
        || arg == "-m32"
        || arg.starts_with("-mfpmath=")
        || arg.starts_with("-mno-movbe")
        || arg.contains("x86_64-unknown-linux")
        || arg.contains("i386-unknown-linux");
      if drop {
        eprintln!("bindgen: dropping x86-only clang_arg for {target_arch}: {arg}");
      }
      !drop
    });
  }
  eprintln!("bindgen raw GN args: {args:?}");
  eprintln!(
    "bindgen env BINDGEN_EXTRA_CLANG_ARGS={:?}",
    env::var("BINDGEN_EXTRA_CLANG_ARGS")
  );
  eprintln!("bindgen clang_args: {clang_args:?}");"""
assert old in s, "v1 echo anchor not found (v1 patch must run first)"
s = s.replace(old, new, 1)
old2 = """    .parse_callbacks(Box::new(bindgen::CargoCallbacks::new()))"""
new2 = """    .parse_callbacks(Box::new(bindgen::CargoCallbacks::new()))
    .detect_include_paths(false)"""
assert old2 in s, "parse_callbacks anchor not found"
s = s.replace(old2, new2, 1)
open(p, "w").write(s)
print("patched build.rs x86-flag filter v2")
PYEOF3
    echo "Patched bindgen x86-flag filter v2 in $brs"
  fi
  seeded=1
done
if [ "$seeded" != 1 ]; then
  echo "ERROR: no v8 crate copy with third_party/icu/flutter_desktop/icudtl.dat found under $HOME/.cargo/registry/src -- seed did NOT happen, refusing to build blind."
  ls -d "$HOME"/.cargo/registry/src/*/v8-* 2>&1 || true
  exit 1
fi

# The v8 build script derives its GN output dir by walking up from
# Cargo's OUT_DIR: target/$TARGET/release/gn_out. Pre-create it (and
# obj/) so no stage can die on a missing output directory.
mkdir -p "target/$TARGET/release/gn_out/obj"

# Render ON (screenshots/screencast), stealth + WebGL OFF for Android.
# Jobs: cargo's -j is forwarded to ninja as NUM_JOBS by the v8 build
# script, so -j2 would compile all of V8 with 2 jobs and risk the
# CI timeout. Default to the machine's cores, capped at 4 (memory).
JOBS="${CARGO_BUILD_JOBS:-}"
if [ -z "$JOBS" ]; then
  JOBS=$(nproc 2>/dev/null || echo 2)
  [ "$JOBS" -gt 4 ] && JOBS=4
fi
echo "cargo jobs=$JOBS (also forwarded to ninja for the V8 compile)"

# Bindgen (v8 build.rs build_binding) has no Android branch: it adds no
# --sysroot for target_os=android, so libclang parses V8's libc++ headers
# against the HOST glibc in /usr/include and dies on bits/wordsize.h
# (multiarch header absent for aarch64 target). Reproduced locally with
# clang 23; adding the NDK sysroot fixes the parse. Pass it through
# BINDGEN_EXTRA_CLANG_ARGS, which bindgen appends to its clang args.
SYSROOT="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG/sysroot"
[ -d "$SYSROOT/usr/include" ] || { echo "ERROR: NDK sysroot missing: $SYSROOT"; exit 1; }
# Do NOT append inherited BINDGEN_EXTRA_CLANG_ARGS: run #10 bindgen died
# on an x86-only flag (-msse3) with the aarch64 target, and the only
# arg sources are GN defines (get_bindgen_args.py), build.rs clang_args,
# and this env var. Set it exactly, and clear target-specific variants
# bindgen also reads.
unset BINDGEN_EXTRA_CLANG_ARGS_AARCH64_LINUX_ANDROID BINDGEN_EXTRA_CLANG_ARGS_AARCH64 || true
# bindgen 0.72 get_target_dependent_env_var reads the RAW target and
# underscore form with original case: BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android
unset BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android BINDGEN_EXTRA_CLANG_ARGS_aarch64 || true
unset 'BINDGEN_EXTRA_CLANG_ARGS_aarch64-linux-android' || true
echo "bindgen env before set:"; env | grep -i bindgen || echo "  (none)"
# --no-default-config: libclang must not load clang.cfg-style default
# config files (run #14 -msse3 source unproven; this closes that door).
export BINDGEN_EXTRA_CLANG_ARGS="--target=${TARGET}29 --sysroot=$SYSROOT --no-default-config"
echo "BINDGEN_EXTRA_CLANG_ARGS=$BINDGEN_EXTRA_CLANG_ARGS"
# Prefer newest system libclang if present (bindgen wants Clang 19+);
# NDK r27c ships clang 18 and no libclang.so, so do not point there.
if [ -z "${LIBCLANG_PATH:-}" ]; then
  for d in /usr/lib/llvm-23/lib /usr/lib/llvm-22/lib /usr/lib/llvm-21/lib /usr/lib/llvm-20/lib /usr/lib/llvm-19/lib /usr/lib/llvm-18/lib /usr/lib/llvm-17/lib /usr/lib/llvm-16/lib /usr/lib/llvm-15/lib /usr/lib/llvm-14/lib; do
    if ls "$d"/libclang.so* >/dev/null 2>&1; then export LIBCLANG_PATH="$d"; break; fi
  done
fi
echo "LIBCLANG_PATH=${LIBCLANG_PATH:-<unset, bindgen default search>}"

LOG="android-engine-build.log"
set +e
cargo build --release -vv -j "$JOBS" \
  -p obscura-cli --bins --features render --target "$TARGET" 2>&1 | tee "$LOG"
status=${PIPESTATUS[0]}
set -e
if [ "$status" != 0 ]; then
  echo "== cargo build FAILED with exit $status =="
  echo "== last 300 lines of $LOG =="
  tail -n 300 "$LOG" || true
  echo "== gn_out state =="
  ls -la "target/$TARGET/release/gn_out" 2>&1 | head -n 50 || true
  [ -f "target/$TARGET/release/gn_out/args.gn" ] \
    && { echo "-- args.gn --"; cat "target/$TARGET/release/gn_out/args.gn"; } || true
  df -h . | tail -n 1 || true
  exit "$status"
fi

OUT="android-app/app/src/main/jniLibs/arm64-v8a"
mkdir -p "$OUT"
cp "target/$TARGET/release/mexo-browser" "$OUT/libmexo-browser.so"
cp "target/$TARGET/release/mexo-browser-worker" "$OUT/libmexo-browser-worker.so"
chmod +x "$OUT"/*.so
echo "Engine staged in $OUT"
echo "Now build the APK: cd android-app && ./gradlew assembleDebug"
