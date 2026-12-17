#!/usr/bin/env bash
# Generate the app icon set + launcher Logo.png from the committed
# base64 source (ios/LEC/LEC/Logo.png.b64, the user-approved red/gold
# LEC logo). Binary PNGs are not committed: the GitHub connector push
# path is UTF-8 only, so the logo lives in the repo as text and is
# materialised here before xcodebuild (both build scripts call this).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/ios/LEC/LEC/Logo.png.b64"
APPICON="$ROOT/ios/LEC/LEC/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$APPICON"
python3 - "$SRC" "$ROOT/ios/LEC/LEC/Logo.png" << 'PY'
import base64, pathlib, sys
data = base64.b64decode(pathlib.Path(sys.argv[1]).read_text())
pathlib.Path(sys.argv[2]).write_bytes(data)
PY
# sips ships with macOS/Xcode; resize the 512px source per slot.
for spec in "20 2" "20 3" "29 2" "29 3" "40 2" "40 3" "60 2" "60 3"; do
  set -- $spec
  px=$(( $1 * $2 ))
  sips -z "$px" "$px" "$ROOT/ios/LEC/LEC/Logo.png" \
    --out "$APPICON/AppIcon-$1x$1@$2x.png" >/dev/null
done
sips -z 1024 1024 "$ROOT/ios/LEC/LEC/Logo.png" \
  --out "$APPICON/AppIcon-1024.png" >/dev/null
echo "icon generated: $APPICON"
