#!/usr/bin/env bash
# Fail if game-file shaped artifacts appear in the given directories.
# LEC ships no game files and CI must never produce or upload any.
# Usage: ci/check-no-game-files.sh <dir> [dir...]
set -euo pipefail

status=0
for dir in "$@"; do
  [ -d "$dir" ] || continue
  # -iname covers case variants; .git internals are not build output.
  found="$(find "$dir" -path '*/.git' -prune -o -type f \( \
      -iname '*.jar' -o -iname '*.class' -o -iname 'server.jar' \
      -o -iname '*.mca' -o -iname '*.mcc' -o -iname 'level.dat' \
      -o -iname '*.nbt' -o -iname 'options.txt' \) -print)"
  if [ -n "$found" ]; then
    echo "Game-file shaped files found under $dir:" >&2
    echo "$found" >&2
    status=1
  fi
done
[ "$status" -eq 0 ] && echo "No game-file shaped files found."
exit "$status"
