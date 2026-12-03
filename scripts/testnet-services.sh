#!/usr/bin/env bash
# Runs the Qorvex services against the Base Sepolia deployment (API on :8787): indexer, relay, keeper (price
# pusher signing with the operator oracle set, checkpoints, intents, queue), UniswapX filler, share-class upkeep,
# demo curator bot, market simulator, test-token faucet and the Brevis bridge (DEMO=1).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091
set -a; source "$ROOT/.testnet/keys.env"; set +a
export DEPLOYMENT="$ROOT/contracts/deployments/base-sepolia.json"
export RPC_URL="${RPC_URL:-https://sepolia.base.org}"
export DB_PATH="${DB_PATH:-$ROOT/.testnet/qorvex.db}"
export KEEPER_PRIVATE_KEY="$KEEPER_KEY"
export MARKET_SIM_KEY="$MARKET_KEY"
export CURATOR_BOT_KEY="$CURATOR_SIGNING_KEY"
export BREVIS_BRIDGE_KEY
export ORACLE_SIGNER_KEYS
export DEMO="${DEMO:-1}"
export POLL_MS="${POLL_MS:-4000}"
# public sepolia.base.org caps eth_getLogs at 200 blocks; raise with a private RPC
export LOG_BATCH="${LOG_BATCH:-200}"
cd "$ROOT/services" && exec npx tsx src/index.ts
