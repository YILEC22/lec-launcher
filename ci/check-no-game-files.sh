#!/usr/bin/env bash
# Fail if game-file shaped artifacts appear in the given directories.
# LEC ships no game files and CI must never produce or upload any.
# Usage: ci/check-no-game-files.sh <dir> [dir...]
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: check-no-game-files.sh <dir> [dir...]" >&2
  exit 2
fi
status=0
for dir in "$@"; do
  # A missing directory is a failure, not a pass: a typo'd artifact
  # path must not turn this gate into a vacuous green.
  if [ ! -d "$dir" ]; then
    echo "FAIL: $dir does not exist; cannot check it for game files" >&2
    status=1
    continue
  fi
  # -iname covers case variants; .git internals are not build output.
  # engine/upstream is the pinned Horizon checkout (gitignored, fetched
  # by ci/prepare-upstream.sh): its own test fixtures are not LEC game
  # files and must not fail this check (Skeleton #12). target/ is cargo
  # build output. Everything else — LEC's own tree and any app bundle
  # passed in — is still scanned.
  found="$(find "$dir" \( -path '*/.git' -o -path '*/engine/upstream' \
      -o -path '*/target' \) -prune -o -type f \( \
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
