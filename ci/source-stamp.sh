#!/usr/bin/env bash
# Make cargo's mtime-based freshness check work across CI runs.
#
# The problem this fixes: every CI run checks out this repo and
# fetches the pinned upstream fresh, so every source file's mtime is
# "now" — newer than the artifacts restored from the cargo cache.
# Cargo decides freshness by mtime, so it recompiled the Horizon
# crates (the expensive part) on every run no matter how good the
# cache was. That is why engine builds stayed ~45-60 min.
#
# The fix, with a content guard so it can never serve stale code:
# a stamp file inside target/ records a hash of everything that
# determines the engine build's inputs (pinned commit, patch files,
# lec-bridge sources, workspace manifests + lockfile). When the
# restored stamp matches the current inputs, the inputs are by
# construction byte-identical to the ones the cached artifacts were
# built from, so source mtimes are rewound to a fixed past date and
# cargo correctly sees the artifacts as fresh. When the stamp
# differs (patch changed, bridge changed, lockfile changed), nothing
# is rewound: fresh checkout mtimes force the rebuild that the
# change requires, and `record` writes the new stamp after a
# successful cargo build.
#
# CI only: on a developer machine, upstream may carry hand edits
# beyond the patch set, which the stamp cannot see. Set
# LEC_NO_MTIME_NORMALIZE=1 to disable even in CI.
#
# Usage:
#   ci/source-stamp.sh check    # before cargo; rewinds if stamp matches
#   ci/source-stamp.sh record   # after successful cargo; writes stamp
#   ci/source-stamp.sh hash     # print input hash (debugging/cache
#                               # forensics; works outside CI)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
STAMP_FILE="$ROOT/target/.lec-source-stamp"
MODE="${1:?usage: source-stamp.sh check|record|hash}"

# `hash` is pure and changes nothing, so it runs outside CI too.
if [ "$MODE" != "hash" ] && \
   { [ "${CI:-}" != "true" ] || [ "${LEC_NO_MTIME_NORMALIZE:-}" = "1" ]; }; then
  echo "source-stamp: skipped (not CI, or disabled)"
  exit 0
fi

# Hash of build inputs. Paths included so a renamed file also counts.
# engine/upstream itself is not hashed: pinned commit + patches
# determine its content, and hashing ~10k files every run is waste.
# The input set deliberately matches the workflow's target-cache key
# (engine-app.yml hashFiles: patches, Cargo.toml, Cargo.lock, crates/**,
# ci/build-engine-app.sh): if the stamp could change without the key
# changing, an exact cache hit would restore a stale stamp, never
# rewind, and never re-save — recompiling every run. Keep them in sync.
input_hash() {
  {
    grep -E '^(commit|rust_toolchain) *=' engine/UPSTREAM.toml
    {
      ls engine/patches/0*.patch
      echo Cargo.toml; echo Cargo.lock
      find crates -type f
      echo ci/build-engine-app.sh
    } | LC_ALL=C sort | while IFS= read -r f; do
      echo "== $f"
      cat "$f"
    done
  } | { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi; } | cut -d' ' -f1
}

current="$(input_hash)"

case "$MODE" in
  hash)
    printf '%s\n' "$current"
    ;;
  check)
    if [ -f "$STAMP_FILE" ] && [ "$(cat "$STAMP_FILE")" = "$current" ]; then
      echo "source-stamp: inputs unchanged ($current), rewinding source mtimes"
      # Fixed past date; artifacts restored from cache are newer.
      # .git internals excluded: git does not need rewinding and
      # touching them can confuse git's own index stat cache.
      for dir in engine/upstream crates; do
        [ -d "$dir" ] || continue
        find "$dir" -path '*/.git/*' -prune -o -type f \
          -exec touch -t 202001010000 {} +
      done
      touch -t 202001010000 Cargo.toml Cargo.lock engine/UPSTREAM.toml
    else
      echo "source-stamp: inputs changed or no stamp; leaving mtimes (rebuild as needed)"
    fi
    ;;
  record)
    mkdir -p "$(dirname "$STAMP_FILE")"
    printf '%s' "$current" > "$STAMP_FILE"
    echo "source-stamp: recorded $current"
    ;;
  *)
    echo "usage: source-stamp.sh check|record|hash" >&2
    exit 2
    ;;
esac
