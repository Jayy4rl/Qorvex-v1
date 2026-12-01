#!/usr/bin/env bash
# Stop the local stack started by local-up.sh.
STATE="$(cd "$(dirname "$0")/.." && pwd)/.local"
for p in services anvil; do
  [ -f "$STATE/$p.pid" ] && kill "$(cat "$STATE/$p.pid")" 2>/dev/null && rm -f "$STATE/$p.pid"
done
pkill -f "tsx src/index.ts" 2>/dev/null || true
echo stopped
