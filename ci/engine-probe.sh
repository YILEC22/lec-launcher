#!/usr/bin/env bash
# Engine iOS compile probe: cargo check the pinned Horizon baseline crate by
# crate for aarch64-apple-ios, recording every result instead of stopping at
# the first failure. This probe *measures* the port; it patches nothing.
#
# Usage: ci/engine-probe.sh <upstream-dir> <output-dir>
# Env:   PROBE_STRICT=0  exit 0 even when crates fail (default: exit 1)
#        PROBE_TARGET    override target triple (default aarch64-apple-ios)
set -uo pipefail

upstream="${1:?usage: engine-probe.sh <upstream-dir> <output-dir>}"
out="${2:?usage: engine-probe.sh <upstream-dir> <output-dir>}"
target="${PROBE_TARGET:-aarch64-apple-ios}"
strict="${PROBE_STRICT:-1}"
mkdir -p "$out/logs"

# Ordered from low-level to the full client, so the summary reads as "how far
# up the stack does iOS get". Format: crate|extra cargo args
# Choices, from the pinned upstream manifests:
# - horizon-threads/horizon-client: system-allocator, so mimalloc (a C
#   library) is not the first thing we fight on iOS.
# - horizon-client: --no-default-features turns off audio, controllers and
#   horizon-extras for the first probe; each gets its own probe later.
# - horizon-client-lib: --no-default-features for the same reason.
# Unpatched baseline measured 10/15 on a real Mac (probe #3); the five
# failures were clipboard/wayland, keyboard extensions, and wgpu Vulkan.
# With LEC P1-P3 applied it measured 15/15 on a real Mac (probe #4).
# The workflow now applies 0001-0013 (entry/title/window drafts on top);
# this probe still checks the same 15 crates — horizon-game/mod-host
# are covered by the engine-app build instead.
probes=(
  "horizon-core|"
  "horizon-simd|"
  "horizon-threads|--features system-allocator"
  "horizon-world|"
  "horizon-protocol|"
  "horizon-assets|"
  "horizon-items|"
  "horizon-command|"
  "horizon-chunk-store|"
  "horizon-client-core|"
  "horizon-client-input|"
  "horizon-client-render|"
  "horizon-gameplay|"
  "horizon-client-lib|--no-default-features"
  "horizon-client|--no-default-features --features system-allocator"
)

export CARGO_INCREMENTAL=0
export CARGO_PROFILE_DEV_DEBUG=0
export CARGO_TERM_COLOR=never

{
  echo "date: $(date -u +%FT%TZ)"
  echo "upstream: $(git -C "$upstream" rev-parse HEAD 2>/dev/null || echo unknown)"
  echo "target: $target"
  rustc --version 2>&1
  cargo --version 2>&1
  xcodebuild -version 2>&1 || echo "xcodebuild: not available"
  xcrun --sdk iphoneos --show-sdk-version 2>&1 || true
  uname -a
} > "$out/environment.txt"
cat "$out/environment.txt"

printf 'crate\tresult\tseconds\targs\n' > "$out/results.tsv"
{
  echo "## Engine iOS compile probe"
  echo
  echo "- Upstream: \`$(git -C "$upstream" rev-parse HEAD 2>/dev/null || echo unknown)\`"
  echo "- Target: \`$target\` (cargo check, --locked)"
  echo "- Patches: ${PROBE_PATCHES:-none reported}"
  echo
  echo "| crate | result | seconds | extra args |"
  echo "|---|---|---|---|"
} > "$out/summary.md"

failures=0
for entry in "${probes[@]}"; do
  crate="${entry%%|*}"
  extra="${entry#*|}"
  log="$out/logs/$crate.log"
  echo "=== $crate $extra"
  start="$(date +%s)"
  # shellcheck disable=SC2086 # extra is our own fixed arg list above
  if (cd "$upstream" && cargo check --locked -p "$crate" --target "$target" $extra) \
       > "$log" 2>&1; then
    result="pass"
  else
    result="FAIL"
    failures=$((failures + 1))
  fi
  seconds=$(( $(date +%s) - start ))
  printf '%s\t%s\t%s\t%s\n' "$crate" "$result" "$seconds" "$extra" >> "$out/results.tsv"
  printf '| %s | %s | %s | %s |\n' "$crate" "$result" "$seconds" "${extra:-—}" >> "$out/summary.md"
  echo "    $result (${seconds}s) — log: logs/$crate.log"
  if [ "$result" = "FAIL" ]; then
    echo "    first errors:"
    grep -m 5 -E '^(error|warning: unused)' "$log" | sed 's/^/      /' || true
  fi
done

{
  echo
  echo "Failures: $failures / ${#probes[@]}. Full logs are in the probe artifact."
  echo "A failing row is probe data, not a surprise: see docs/ENGINE_PROBE.md."
} >> "$out/summary.md"
cat "$out/summary.md"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$out/summary.md" >> "$GITHUB_STEP_SUMMARY"

if [ "$failures" -gt 0 ] && [ "$strict" = "1" ]; then
  exit 1
fi
exit 0
