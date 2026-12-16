#!/usr/bin/env bash
# Fetch exactly the Horizon commit pinned in engine/UPSTREAM.toml.
# Public source dependency only: no game files, no assets, no credentials.
# Usage: ci/fetch-upstream.sh <destination-dir>
set -euo pipefail

dest="${1:?usage: fetch-upstream.sh <destination-dir>}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pin="$repo_root/engine/UPSTREAM.toml"

# Tiny, dependency-free reader for our own flat pin file: key = "value".
read_pin() {
  sed -n "s/^$1 *= *\"\(.*\)\"$/\1/p" "$pin" | head -n 1
}

repository="$(read_pin repository)"
commit="$(read_pin commit)"
[ -n "$repository" ] && [ -n "$commit" ] || {
  echo "engine/UPSTREAM.toml is missing repository or commit" >&2
  exit 1
}

echo "Upstream: $repository @ $commit"
mkdir -p "$dest"
git -C "$dest" init -q
git -C "$dest" remote add origin "$repository" 2>/dev/null || \
  git -C "$dest" remote set-url origin "$repository"
# Depth-1 fetch of the exact SHA: no moving branch, no history we don't need.
git -C "$dest" fetch -q --depth 1 origin "$commit"
git -C "$dest" checkout -q --detach FETCH_HEAD

actual="$(git -C "$dest" rev-parse HEAD)"
[ "$actual" = "$commit" ] || {
  echo "pinned commit mismatch: wanted $commit, got $actual" >&2
  exit 1
}
echo "Checked out $actual"
