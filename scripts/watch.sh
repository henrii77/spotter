#!/bin/sh
# Reinstalls Spotter.app whenever the sources change, so the installed app tracks your working tree.
#   scripts/watch.sh               polls every 2s (uses fswatch instead if installed)
set -u
cd "$(dirname "$0")/.."

snapshot() { find Sources Package.swift -type f -exec stat -f '%m %N' {} + 2>/dev/null | sort | shasum; }

scripts/install.sh || echo "watch: install failed, waiting for changes" >&2
if command -v fswatch >/dev/null; then
  fswatch -o -l 1 Sources Package.swift | while read -r _; do
    scripts/install.sh || echo "watch: install failed, waiting for changes" >&2
  done
else
  last=$(snapshot)
  while sleep 2; do
    now=$(snapshot)
    [ "$now" = "$last" ] && continue
    last=$now
    scripts/install.sh || echo "watch: install failed, waiting for changes" >&2
  done
fi
