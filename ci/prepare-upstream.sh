#!/usr/bin/env bash
# Prepare engine/upstream: the pinned Horizon baseline + LEC patches
# 0001-0016. The checkout is gitignored and never committed; this script
# is how CI (and a fresh local clone) materializes it.
#
# Why every cargo job runs this, even shell-only ones: lec-bridge's
# optional `engine` feature path-depends on crates inside the checkout,
# and cargo needs those manifests to exist just to resolve the
# workspace, feature on or off.
#
# Idempotent: an existing checkout at the pinned commit with patches
# already applied (e.g. a developer's long-lived tree) is left alone.
# A checkout at the wrong commit is a hard error, not a silent reset:
# it may hold work.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/engine/upstream"
PIN="$ROOT/engine/UPSTREAM.toml"

read_pin() {
  sed -n "s/^$1 *= *\"\(.*\)\"$/\1/p" "$PIN" | head -n 1
}
commit="$(read_pin commit)"

if [ -d "$DEST/crates/horizon-game" ]; then
  actual="$(git -C "$DEST" rev-parse HEAD 2>/dev/null || echo unknown)"
  if [ "$actual" != "$commit" ]; then
    echo "FAIL: engine/upstream is at $actual, pinned is $commit." >&2
    echo "Move it aside and re-run; this script will not reset it." >&2
    exit 1
  fi
  echo "upstream already present at $commit"
else
  bash "$ROOT/ci/fetch-upstream.sh" "$DEST"
fi

for patch in "$ROOT"/engine/patches/0*.patch; do
  if git -C "$DEST" apply --reverse --check "$patch" 2>/dev/null; then
    echo "already applied: $(basename "$patch")"
  else
    echo "applying: $(basename "$patch")"
    git -C "$DEST" apply --check "$patch"
    git -C "$DEST" apply "$patch"
  fi
done
git -C "$DEST" status --short | head -n 50
echo "upstream prepared: $commit + patches 0001-0016"
