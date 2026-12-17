#!/usr/bin/env bash
# Prune a cargo target dir + cargo home down to what a later build
# actually reuses, before actions/cache saves them.
#
# Why: the cache is capped (10 GB per repo, LRU eviction) and every
# save uploads the whole tarball. Caching unpruned target/ + registry
# meant multi-GB saves that evicted each other, while most of the
# bytes (debug builds, incremental state, examples, .crate tarballs
# whose sources are already extracted) are never reused by the
# release iOS build. Locally target/ was 4.6 GB of which the iOS
# release deps were ~1.2 GB.
#
# Kept, deliberately: release deps (.rlib/.rmeta), fingerprints, and
# build-script outputs (target/<triple>/release/build/*/out) — cargo
# freshness checks need all three, dropping any forces recompiles.
# Registry src/ + index metadata are kept; registry/cache/*.crate is
# dropped because cargo builds from the extracted src/ and only
# re-downloads a .crate when the lockfile asks for a new version.
#
# Usage: ci/prune-cargo-cache.sh [target-dir] [cargo-home]
# Both optional; missing dirs are skipped. Safe to run repeatedly.
set -euo pipefail

TARGET_DIR="${1:-target}"
CARGO_HOME_DIR="${2:-${CARGO_HOME:-$HOME/.cargo}}"
# Warn (never fail the build) when the pruned cache is still large
# enough to threaten the repo-wide 10 GB cache cap / LRU eviction.
PRUNE_WARN_GB="${PRUNE_WARN_GB:-8}"

# This script rm -rf's subdirectories of its arguments; refuse the
# obviously-wrong roots so a typo cannot delete outside the cache.
for dir in "$TARGET_DIR" "$CARGO_HOME_DIR"; do
  case "$dir" in
    ""|"/"|"."|".."|"$HOME")
      echo "FAIL: refusing to prune '$dir'" >&2; exit 2 ;;
  esac
done

size() { du -sh "$1" 2>/dev/null | cut -f1 || echo "?"; }

if [ -d "$TARGET_DIR" ]; then
  echo "target before prune: $(size "$TARGET_DIR") ($TARGET_DIR)"
  # Host debug/release builds: the engine job only reuses the iOS
  # release tree. Host artifacts belong to skeleton.yml's bridge job,
  # which has its own cache.
  rm -rf "$TARGET_DIR/debug" "$TARGET_DIR/release" "$TARGET_DIR/doc" \
         "$TARGET_DIR/incremental"
  # NOTE: target/.lec-source-stamp must survive pruning: it is what
  # lets the next run prove cached artifacts match current inputs
  # (ci/source-stamp.sh). Nothing here touches dotfiles in target/.
  for triple_dir in "$TARGET_DIR"/*/; do
    [ -d "$triple_dir" ] || continue
    # Incremental state is useless with CARGO_INCREMENTAL=0 and is
    # the first thing cargo discards on any fingerprint change.
    rm -rf "$triple_dir/incremental" "$triple_dir/release/incremental" \
           "$triple_dir/debug"
    rm -rf "$triple_dir/release/examples" "$triple_dir/release/deps/examples"
  done
  echo "target after prune:  $(size "$TARGET_DIR")"
else
  echo "no target dir at $TARGET_DIR, skipping"
fi

if [ -d "$CARGO_HOME_DIR" ]; then
  echo "cargo home before prune: $(size "$CARGO_HOME_DIR") ($CARGO_HOME_DIR)"
  rm -rf "$CARGO_HOME_DIR/registry/cache"
  # NOTE: registry/src/*/.cargo-ok must stay: it marks extraction as
  # complete, and without it cargo would try to re-extract from the
  # .crate files just deleted above.
  echo "cargo home after prune:  $(size "$CARGO_HOME_DIR")"
else
  echo "no cargo home at $CARGO_HOME_DIR, skipping"
fi

# Final size report: what actions/cache is about to upload.
total_kb=0
for dir in "$TARGET_DIR" "$CARGO_HOME_DIR"; do
  [ -d "$dir" ] || continue
  kb="$(du -sk "$dir" 2>/dev/null | cut -f1)"
  total_kb=$((total_kb + kb))
done
echo "cache payload after prune: $((total_kb / 1024)) MB (target + cargo home)"
if [ "$total_kb" -gt $((PRUNE_WARN_GB * 1024 * 1024)) ]; then
  echo "::warning::pruned cargo cache is over ${PRUNE_WARN_GB} GB; it may evict other caches (10 GB repo cap)"
fi
