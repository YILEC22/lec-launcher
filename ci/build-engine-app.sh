#!/usr/bin/env bash
# Build the iOS app with the Horizon engine core really linked in.
#
# Shape: prepare pinned upstream + LEC patches 0001-0010
# (ci/prepare-upstream.sh), cargo-build lec-bridge with the `engine`
# feature for aarch64-apple-ios (release; audio/controllers/extras off,
# system allocator — see crates/lec-bridge/Cargo.toml), then xcodebuild
# the shell with LEC_BRIDGE_LINKED and the static library plus the
# native libraries rustc says it needs.
#
# Smoke criterion (CI-verifiable, no device claim): LEC.app exists,
# _lec_app_main is in the app binary, and an engine symbol
# (horizon_game run_client) survived linking — i.e. the engine core is
# in the binary, not dead-stripped away. This proves compile + link
# only: not signing, installing, launching, Metal presentation, or the
# title screen. Those need a device.
#
# Env: SYMROOT (xcodebuild output root), ENGINE_APP_OUT (optional dir
# to copy LEC.app into, for CI artifact upload).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SYMROOT="${SYMROOT:-${RUNNER_TEMP:-/tmp}/lec-engine-build}"
LIB_DIR="$ROOT/target/aarch64-apple-ios/release"
export CARGO_INCREMENTAL=0
export CARGO_PROFILE_RELEASE_DEBUG=0
export CARGO_TERM_COLOR=never

bash ci/prepare-upstream.sh

# --print native-static-libs makes rustc report the system libraries
# and frameworks the static library needs on the final link line
# (Metal, UIKit, Security, iconv, ...). Capture that line instead of
# hand-maintaining a framework list that rots as features change.
build_log="$(mktemp)"
trap 'rm -f "$build_log"' EXIT
cargo rustc -p lec-bridge --features engine \
  --target aarch64-apple-ios --release -- --print native-static-libs \
  2>&1 | tee "$build_log"
ls -lh "$LIB_DIR/liblec_bridge.a"

native_libs="$(sed -n 's/^note: native-static-libs: //p' "$build_log" | tail -n 1)"
if [ -z "$native_libs" ]; then
  echo "FAIL: rustc did not report native-static-libs" >&2
  exit 1
fi
echo "native-static-libs: $native_libs"

# Symbol checks via the Rust toolchain's llvm-nm when available: Xcode's
# nm is older than the pinned Rust LLVM and errors on Rust objects
# (Skeleton #10). grep decides; nm's exit code does not.
NM_BIN="nm"
sysroot="$(rustc --print sysroot 2>/dev/null || true)"
host="$(rustc -vV 2>/dev/null | sed -n 's/^host: //p')"
if [ -n "$sysroot" ] && [ -n "$host" ] && [ -x "$sysroot/lib/rustlib/$host/bin/llvm-nm" ]; then
  NM_BIN="$sysroot/lib/rustlib/$host/bin/llvm-nm"
elif command -v rustup >/dev/null 2>&1; then
  rustup component add llvm-tools >/dev/null 2>&1 || true
  if [ -n "$sysroot" ] && [ -n "$host" ] && [ -x "$sysroot/lib/rustlib/$host/bin/llvm-nm" ]; then
    NM_BIN="$sysroot/lib/rustlib/$host/bin/llvm-nm"
  fi
fi
echo "symbol checker: $NM_BIN"

check_symbol() { # file, extended-regex
  ( set +o pipefail; "$NM_BIN" "$1" 2>/dev/null | grep -E "$2" | head -n 3 )
}

if ! check_symbol "$LIB_DIR/liblec_bridge.a" ' T _lec_app_main$'; then
  echo "FAIL: _lec_app_main not in liblec_bridge.a" >&2
  exit 1
fi
if ! check_symbol "$LIB_DIR/liblec_bridge.a" 'run_client'; then
  echo "FAIL: no run_client symbol in liblec_bridge.a; engine not in the library" >&2
  exit 1
fi

# SYMROOT, not -derivedDataPath (Skeleton #4). The exported symbol keeps
# _lec_app_main visible to nm after Release stripping; the engine is
# reachable from it, so dead-strip keeps what the title path uses.
# shellcheck disable=SC2086 # native_libs is rustc's own flag list
bash ci/make-icon.sh

xcodebuild \
  -project ios/LEC/LEC.xcodeproj \
  -target LEC \
  -configuration Release \
  -sdk iphoneos \
  SYMROOT="$SYMROOT" \
  LIBRARY_SEARCH_PATHS="$LIB_DIR" \
  OTHER_LDFLAGS="-llec_bridge -Wl,-exported_symbol,_lec_app_main $native_libs" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=LEC_BRIDGE_LINKED \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

APP="$(find "$SYMROOT" -maxdepth 3 -name 'LEC.app' -print -quit)"
if [ -z "$APP" ]; then
  echo "FAIL: LEC.app not found under $SYMROOT" >&2
  exit 1
fi
echo "app: $APP"
file "$APP/LEC"
du -sh "$APP" "$APP/LEC"
if ! check_symbol "$APP/LEC" ' T _lec_app_main$'; then
  echo "FAIL: _lec_app_main not in app binary; bridge not linked" >&2
  exit 1
fi
if ! check_symbol "$APP/LEC" 'run_client'; then
  echo "FAIL: no run_client symbol in app binary; engine dead-stripped or not linked" >&2
  exit 1
fi

if [ -n "${ENGINE_APP_OUT:-}" ]; then
  mkdir -p "$ENGINE_APP_OUT"
  cp -R "$APP" "$ENGINE_APP_OUT/"
  echo "copied app to $ENGINE_APP_OUT/LEC.app"
fi
echo "smoke ok: engine core linked into LEC.app (unsigned, not run)"
