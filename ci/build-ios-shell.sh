#!/usr/bin/env bash
# Build the iOS shell with liblec_bridge.a really linked in (smoke test).
#
# Why a script instead of baking the link settings into the Xcode
# project: the project stays buildable on its own (shell-only fallback,
# no Rust toolchain needed), and this script is the one repeatable way
# to produce the linked build, locally and in CI. It:
#   1. cargo-builds lec-bridge for aarch64-apple-ios (release),
#   2. xcodebuilds the shell with LEC_BRIDGE_LINKED defined and
#      -llec_bridge on the link line, so main.swift actually calls
#      lec_app_main instead of compiling the fallback-only path,
#   3. verifies the smoke criterion: _lec_app_main is present in the
#      built app binary (nm). The symbol is exported explicitly so the
#      check survives Release stripping.
#
# Prerequisites: pinned Rust toolchain + aarch64-apple-ios target
# (CI installs them; see skeleton.yml), Xcode. Unsigned build; this
# proves linking only, not signing, installing, or running.
#
# This is the shell-only shape (engine feature off). The engine build
# is ci/build-engine-app.sh. Upstream is still prepared first: cargo
# needs the engine path-dependency manifests to resolve the workspace
# even with the feature off.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SYMROOT="${SYMROOT:-${RUNNER_TEMP:-/tmp}/lec-build}"
LIB_DIR="$ROOT/target/aarch64-apple-ios/release"

bash ci/prepare-upstream.sh
cargo build -p lec-bridge --target aarch64-apple-ios --release
ls -l "$LIB_DIR/liblec_bridge.a"

# Symbol checks must not rely on Xcode's nm for Rust objects: its LLVM
# is older than the pinned Rust toolchain's, so it errors out on the
# static library even after printing the symbol, and pipefail turned
# that into a script failure before xcodebuild (Skeleton #10). Use the
# Rust toolchain's own llvm-nm (llvm-tools component, installed on
# demand); fall back to system nm only if that is unavailable.
NM_BIN=""
resolve_nm() {
  local sysroot host candidate
  sysroot="$(rustc --print sysroot 2>/dev/null || true)"
  host="$(rustc -vV 2>/dev/null | sed -n 's/^host: //p')"
  candidate="$sysroot/lib/rustlib/$host/bin/llvm-nm"
  if [ -n "$sysroot" ] && [ -n "$host" ] && [ -x "$candidate" ]; then
    NM_BIN="$candidate"
    return
  fi
  if command -v rustup >/dev/null 2>&1; then
    rustup component add llvm-tools >/dev/null 2>&1 || true
    if [ -n "$sysroot" ] && [ -n "$host" ] && [ -x "$candidate" ]; then
      NM_BIN="$candidate"
      return
    fi
  fi
  NM_BIN="nm"
}
resolve_nm
echo "symbol checker: $NM_BIN"

# grep decides, nm's exit code does not: even llvm-nm warns about
# symbol-less objects in the archive, and the fallback system nm may
# error on newer LLVM objects after printing the symbol line.
check_lec_app_main() {
  ( set +o pipefail; "$NM_BIN" "$1" 2>/dev/null | grep -E ' T _lec_app_main$' )
}

if ! check_lec_app_main "$LIB_DIR/liblec_bridge.a"; then
  echo "FAIL: _lec_app_main not in liblec_bridge.a" >&2
  exit 1
fi

# SYMROOT, not -derivedDataPath: xcodebuild rejects -derivedDataPath
# with -target unless a scheme is given (Skeleton #4, exit 64), and
# this hand-written project has no shared scheme.
bash ci/make-icon.sh

xcodebuild \
  -project ios/LEC/LEC.xcodeproj \
  -target LEC \
  -configuration Release \
  -sdk iphoneos \
  SYMROOT="$SYMROOT" \
  LIBRARY_SEARCH_PATHS="$LIB_DIR" \
  OTHER_LDFLAGS="-llec_bridge -Wl,-exported_symbol,_lec_app_main" \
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
if ! check_lec_app_main "$APP/LEC"; then
  echo "FAIL: _lec_app_main not in app binary; bridge not linked" >&2
  exit 1
fi
echo "smoke ok: liblec_bridge.a linked, _lec_app_main present in LEC.app"
