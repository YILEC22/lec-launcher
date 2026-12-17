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
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SYMROOT="${SYMROOT:-${RUNNER_TEMP:-/tmp}/lec-build}"
LIB_DIR="$ROOT/target/aarch64-apple-ios/release"

cargo build -p lec-bridge --target aarch64-apple-ios --release
ls -l "$LIB_DIR/liblec_bridge.a"
nm "$LIB_DIR/liblec_bridge.a" | grep -E ' T _lec_app_main$'

# SYMROOT, not -derivedDataPath: xcodebuild rejects -derivedDataPath
# with -target unless a scheme is given (Skeleton #4, exit 64), and
# this hand-written project has no shared scheme.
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
if ! nm "$APP/LEC" | grep -E ' T _lec_app_main$'; then
  echo "FAIL: _lec_app_main not in app binary; bridge not linked" >&2
  exit 1
fi
echo "smoke ok: liblec_bridge.a linked, _lec_app_main present in LEC.app"
