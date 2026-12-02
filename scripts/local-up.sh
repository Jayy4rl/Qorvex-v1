#!/usr/bin/env bash
# Bring up the full local Qorvex stack: anvil → contracts (DeployLocal) → services (API, indexer, keeper,
# local Data Streams DON, market simulator, demo curator bot). Logs and state go to .local/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$ROOT/.local"
mkdir -p "$STATE"
RPC_URL="${RPC_URL:-http://127.0.0.1:8545}"
DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80   # anvil #0
CURATOR_SIGNING_KEY=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a  # anvil #2

if ! curl -s -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' "$RPC_URL" >/dev/null 2>&1; then
  echo "starting anvil…"
  nohup anvil > "$STATE/anvil.log" 2>&1 < /dev/null &
  echo $! > "$STATE/anvil.pid"
  until grep -q "Listening" "$STATE/anvil.log"; do sleep 0.5; done
fi

echo "deploying contracts…"
(cd "$ROOT/contracts" && forge script script/DeployLocal.s.sol --rpc-url "$RPC_URL" --broadcast --skip-simulation --private-key "$DEPLOYER_KEY" > "$STATE/deploy.log" 2>&1) \
  || { tail -30 "$STATE/deploy.log"; exit 1; }
grep -E "demo vault" "$STATE/deploy.log" || true
echo "deploying release 3/4 integrations (Morpho Blue, Gamma, Arrakis, Zodiac, share classes, legacy passport)…"
(cd "$ROOT/contracts" && forge script script/DeployLocalExtras.s.sol --rpc-url "$RPC_URL" --broadcast --skip-simulation > "$STATE/deploy-extras.log" 2>&1) \
  || { tail -30 "$STATE/deploy-extras.log"; exit 1; }
(cd "$ROOT/contracts" && forge script script/DeployLocalExtras.s.sol --sig "arrakisSetup()" --rpc-url "$RPC_URL" --broadcast >> "$STATE/deploy-extras.log" 2>&1) \
  || { tail -30 "$STATE/deploy-extras.log"; exit 1; }

if command -v go >/dev/null 2>&1; then
  echo "building the local Brevis bridge…"
  (cd "$ROOT/circuits" && go build -o bin/bridge ./cmd/bridge) || echo "warning: Brevis bridge build failed (Brevis features disabled)"
else
  echo "warning: Go not found: the local Brevis bridge (track-record import, ZK backtests) is disabled"
fi

echo "starting services on :8787…"
rm -f "$STATE"/qorvex.db*
(cd "$ROOT/services" && DB_PATH="$STATE/qorvex.db" CURATOR_BOT_KEY="$CURATOR_SIGNING_KEY" RPC_URL="$RPC_URL" nohup npx tsx src/index.ts > "$STATE/services.log" 2>&1 < /dev/null &
  echo $! > "$STATE/services.pid")
until curl -s localhost:8787/health >/dev/null 2>&1; do sleep 1; done
echo "ready: API http://localhost:8787 · run the app with: npm run dev:app (http://localhost:5173)"
