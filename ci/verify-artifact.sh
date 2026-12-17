#!/usr/bin/env bash
# Verify a built LEC.app (and its packaged LEC.ipa, if given) before CI
# uploads it. This is the artifact gate: a green build whose bundle is
# missing its icon, lost the engine symbols, or somehow contains
# game-file-shaped content must fail here, not on the user's phone.
#
# Checks:
#   - Info.plist parses; CFBundleExecutable / CFBundleIdentifier set
#     (expanded values, not $(...) build-setting placeholders);
#     executable exists and carries the exec bit.
#   - Icon present: Assets.car plus an AppIcon*.png in the bundle root
#     or CFBundleIcons/CFBundleIconFiles in the built Info.plist
#     (actool injects the latter; either proves the icon compiled in).
#   - No game-file-shaped files in the .app or inside the .ipa
#     (same rule as ci/check-no-game-files.sh / ci/package-ipa.sh).
#   - .ipa structure: only Payload/ at top level, Payload/<App>.app/
#     with Info.plist + executable (exec bit preserved), zip CRCs ok.
#     Prints size + sha256 for the build summary / SHA256SUMS.
#   - With --require-symbols: _lec_app_main and an engine run_client
#     symbol in the app binary (llvm-nm preferred, see
#     ci/build-engine-app.sh Skeleton #10 note). CI always passes this;
#     local fake-bundle tests omit it because a fake binary has no
#     Mach-O symbols to find.
#
# Usage: ci/verify-artifact.sh [--require-symbols] <LEC.app> [LEC.ipa]
set -euo pipefail

REQUIRE_SYMBOLS=0
if [ "${1:-}" = "--require-symbols" ]; then
  REQUIRE_SYMBOLS=1
  shift
fi
APP="${1:?usage: verify-artifact.sh [--require-symbols] <LEC.app> [LEC.ipa]}"
IPA="${2:-}"

python3 - "$APP" "$IPA" <<'PYEOF'
import hashlib
import os
import plistlib
import sys
import zipfile
from pathlib import Path

app = Path(sys.argv[1])
ipa = Path(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2] else None

def fail(msg):
    print(f"FAIL: {msg}", file=sys.stderr)
    sys.exit(1)

if not app.is_dir() or app.suffix != ".app":
    fail(f"{app} is not a .app directory")
plist_path = app / "Info.plist"
if not plist_path.is_file():
    fail(f"{plist_path} missing")
try:
    info = plistlib.loads(plist_path.read_bytes())
except Exception as exc:
    fail(f"Info.plist does not parse: {exc}")

exe_name = info.get("CFBundleExecutable")
bundle_id = info.get("CFBundleIdentifier")
if not exe_name or not bundle_id:
    fail("Info.plist lacks CFBundleExecutable / CFBundleIdentifier")
for key, value in (("CFBundleExecutable", exe_name),
                   ("CFBundleIdentifier", bundle_id)):
    if "$(" in str(value):
        fail(f"{key} is an unexpanded build setting: {value}")
exe = app / exe_name
if not exe.is_file() or not os.access(exe, os.X_OK):
    fail(f"bundle executable {exe} missing or not executable")
print(f"app: {app} bundle={bundle_id} "
      f"version={info.get('CFBundleShortVersionString', '?')} "
      f"build={info.get('CFBundleVersion', '?')} exe={exe_name}")

# Icon: Assets.car alone could be an empty catalog; require evidence
# the AppIcon set compiled in.
icon_pngs = sorted(p.name for p in app.glob("AppIcon*.png"))
has_icon_keys = bool(info.get("CFBundleIcons") or
                     info.get("CFBundleIconFiles") or
                     info.get("CFBundleIconFile"))
if not (app / "Assets.car").is_file():
    fail("Assets.car missing from app bundle (asset catalog not compiled?)")
if not icon_pngs and not has_icon_keys:
    fail("no AppIcon*.png in bundle and no CFBundleIcons in Info.plist; "
         "app icon did not compile in")
print(f"icon ok: Assets.car + {icon_pngs or 'CFBundleIcons in Info.plist'}")

BANNED_SUFFIXES = {".jar", ".class", ".mca", ".mcc", ".nbt", ".sav"}
BANNED_NAMES = {"level.dat", "options.txt", "server.jar"}

def banned(name):
    p = Path(name)
    return (p.suffix.lower() in BANNED_SUFFIXES
            or p.name.lower() in BANNED_NAMES
            or p.name.lower().endswith(".dat_old"))

for path in app.rglob("*"):
    if path.is_file() and banned(path.name):
        fail(f"game-file-shaped file inside app bundle: {path}")
print("no game-file-shaped files in app bundle")

total = sum(p.stat().st_size for p in app.rglob("*") if p.is_file())
print(f"app size: {total} bytes; executable size: {exe.stat().st_size} bytes")

if ipa is not None:
    if not ipa.is_file():
        fail(f"{ipa} missing")
    with zipfile.ZipFile(ipa) as zf:
        bad = zf.testzip()
        if bad is not None:
            fail(f"ipa zip CRC check failed at {bad}")
        names = zf.namelist()
        top = {name.split("/")[0] for name in names}
        if top != {"Payload"}:
            fail(f"ipa top level must be only Payload/, got {sorted(top)}")
        prefix = f"Payload/{app.name}/"
        for required in ("Info.plist", exe_name, "Assets.car"):
            if prefix + required not in names:
                fail(f"{prefix + required} not in ipa")
        if not any(n.startswith(prefix + "AppIcon") and n.endswith(".png")
                   for n in names) and not has_icon_keys:
            fail("no AppIcon png inside ipa")
        mode = zf.getinfo(prefix + exe_name).external_attr >> 16
        if not mode & 0o100:
            fail("executable lost its exec bit inside ipa")
        for name in names:
            if banned(name):
                fail(f"game-file-shaped file inside ipa: {name}")
    digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
    print(f"ipa ok: {ipa} ({ipa.stat().st_size} bytes)")
    print(f"ipa sha256: {digest}")
PYEOF

if [ "$REQUIRE_SYMBOLS" = "1" ]; then
  EXE_NAME="$(python3 -c '
import plistlib, sys
print(plistlib.loads(open(sys.argv[1], "rb").read())["CFBundleExecutable"])
' "$APP/Info.plist")"
  # Same nm resolution as ci/build-engine-app.sh: Xcode nm is older
  # than the pinned Rust LLVM and errors on Rust objects.
  NM_BIN="nm"
  sysroot="$(rustc --print sysroot 2>/dev/null || true)"
  host="$(rustc -vV 2>/dev/null | sed -n 's/^host: //p')"
  if [ -n "$sysroot" ] && [ -n "$host" ] && \
     [ -x "$sysroot/lib/rustlib/$host/bin/llvm-nm" ]; then
    NM_BIN="$sysroot/lib/rustlib/$host/bin/llvm-nm"
  fi
  echo "symbol checker: $NM_BIN"
  check_symbol() { # file, extended-regex
    ( set +o pipefail; "$NM_BIN" "$1" 2>/dev/null | grep -E "$2" | head -n 3 )
  }
  if ! check_symbol "$APP/$EXE_NAME" ' T _lec_app_main$'; then
    echo "FAIL: _lec_app_main not in app binary; bridge not linked" >&2
    exit 1
  fi
  if ! check_symbol "$APP/$EXE_NAME" 'run_client'; then
    echo "FAIL: no run_client symbol in app binary; engine dead-stripped" >&2
    exit 1
  fi
  echo "symbols ok: _lec_app_main + run_client in $EXE_NAME"
else
  echo "symbols: skipped (pass --require-symbols; CI always does)"
fi
echo "verify ok: $APP${IPA:+ + $IPA}"
