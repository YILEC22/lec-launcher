#!/usr/bin/env bash
# Package an unsigned LEC.app into an unsigned LEC.ipa, in CI, so the
# artifact is directly signable/installable instead of a bare .app
# folder someone has to re-zip by hand (the manual step every round
# until now).
#
# Usage: ci/package-ipa.sh <path-to-LEC.app> <output.ipa>
#
# An .ipa is a zip whose only top-level entry is Payload/<App>.app/.
# The zip is written by python3 (present on macOS runners and Linux)
# rather than ditto, so the exact code path CI runs is the one that
# can be verified locally. Entries are sorted, timestamps pinned, and
# unix modes (including the executable bit and symlinks) preserved, so
# the same .app always produces a byte-identical .ipa. Extended
# attributes / resource forks are not carried: an unsigned xcodebuild
# product has none that matter, and the signing tool re-signs anyway.
#
# This does not sign anything. Signing stays with the user's own
# Apple ID / signing tool on their device.
set -euo pipefail

APP="${1:?usage: package-ipa.sh <LEC.app> <output.ipa>}"
OUT="${2:?usage: package-ipa.sh <LEC.app> <output.ipa>}"

python3 - "$APP" "$OUT" <<'PYEOF'
import hashlib
import os
import plistlib
import stat
import sys
import zipfile
from pathlib import Path

app = Path(sys.argv[1])
out = Path(sys.argv[2])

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
exe = app / exe_name
if not exe.is_file():
    fail(f"bundle executable {exe} missing")
# Note: the exec bit is forced on the zip entry below rather than
# required here — a .app that round-tripped through a plain zip can
# lose it, and the IPA we emit should be correct regardless.

# Never let game-file-shaped content ride along in the IPA, even if it
# somehow got into the .app: same rule as ci/check-no-game-files.sh.
# Keep in sync with ci/check-no-game-files.sh / ci/verify-artifact.sh:
# the full game-file shape list, case-insensitive.
banned_suffixes = {".jar", ".class", ".mca", ".mcc", ".nbt", ".sav"}
banned_names = {"level.dat", "options.txt", "server.jar"}
for path in app.rglob("*"):
    if path.is_file() and (path.suffix.lower() in banned_suffixes
                           or path.name.lower() in banned_names
                           or path.name.lower().endswith(".dat_old")):
        fail(f"game-file-shaped file inside app bundle: {path}")

# Writing the .ipa (or its .tmp) inside the .app would package the
# output into itself; refuse instead of producing a corrupt bundle.
app_resolved = app.resolve()
out_resolved = (out.parent.resolve() / out.name) if out.parent.exists() \
    else out.absolute()
if app_resolved == out_resolved or app_resolved in out_resolved.parents:
    fail(f"output {out} is inside the app bundle {app}")

out.parent.mkdir(parents=True, exist_ok=True)
tmp = out.with_name(out.name + ".tmp")
# Pinned zip timestamp (1980 epoch floor of the zip format) for
# reproducibility; signing tools do not read entry timestamps.
FIXED_DATE = (1980, 1, 1, 0, 0, 0)

entries = []
for path in sorted(app.rglob("*")):
    arc = Path("Payload") / app.name / path.relative_to(app)
    entries.append((path, arc))

with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    # Payload/ itself, so unzip tools show the expected structure.
    payload_info = zipfile.ZipInfo("Payload/", FIXED_DATE)
    payload_info.create_system = 3
    payload_info.external_attr = (stat.S_IFDIR | 0o755) << 16
    zf.writestr(payload_info, b"")
    # Payload/<App>.app/ itself, like ditto-produced IPAs: some
    # unzip/signing tools key off the explicit bundle directory entry.
    app_info = zipfile.ZipInfo(f"Payload/{app.name}/", FIXED_DATE)
    app_info.create_system = 3
    app_info.external_attr = (stat.S_IFDIR | (app.stat().st_mode & 0o777)) << 16
    zf.writestr(app_info, b"")
    for path, arc in entries:
        if path.is_symlink():
            info_entry = zipfile.ZipInfo(str(arc), FIXED_DATE)
            info_entry.create_system = 3  # unix
            info_entry.external_attr = (stat.S_IFLNK | 0o777) << 16
            zf.writestr(info_entry, os.readlink(path))
        elif path.is_dir():
            info_entry = zipfile.ZipInfo(str(arc) + "/", FIXED_DATE)
            info_entry.create_system = 3
            info_entry.external_attr = (stat.S_IFDIR | (path.stat().st_mode & 0o777)) << 16
            zf.writestr(info_entry, b"")
        elif path.is_file():
            info_entry = zipfile.ZipInfo(str(arc), FIXED_DATE)
            info_entry.create_system = 3
            mode = path.stat().st_mode & 0o777
            if path == exe:
                mode |= 0o755
            info_entry.external_attr = (stat.S_IFREG | mode) << 16
            info_entry.compress_type = zipfile.ZIP_DEFLATED
            # Streamed: the app binary is tens of MB, no need to hold
            # every file whole in memory.
            with path.open("rb") as src, zf.open(info_entry, "w") as dst:
                while chunk := src.read(1024 * 1024):
                    dst.write(chunk)

# Verify what we just wrote before calling it done: structure, the
# executable entry with its exec bit, and zip integrity (testzip
# decompresses every entry and checks CRCs).
with zipfile.ZipFile(tmp) as zf:
    bad = zf.testzip()
    if bad is not None:
        tmp.unlink(missing_ok=True)
        fail(f"zip CRC check failed at {bad}")
    names = zf.namelist()
    top = {name.split("/")[0] for name in names}
    if top != {"Payload"}:
        tmp.unlink(missing_ok=True)
        fail(f"ipa top level must be only Payload/, got {sorted(top)}")
    exe_arc = f"Payload/{app.name}/{exe_name}"
    if exe_arc not in names:
        tmp.unlink(missing_ok=True)
        fail(f"{exe_arc} not in ipa")
    mode = zf.getinfo(exe_arc).external_attr >> 16
    if not mode & 0o100:
        tmp.unlink(missing_ok=True)
        fail(f"{exe_arc} lost its executable bit in the ipa")

tmp.replace(out)
digest = hashlib.sha256(out.read_bytes()).hexdigest()
print(f"ipa: {out} ({out.stat().st_size} bytes, bundle {bundle_id})")
print(f"ipa sha256: {digest}")
PYEOF
