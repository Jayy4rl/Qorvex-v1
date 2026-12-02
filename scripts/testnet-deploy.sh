#!/usr/bin/env bash
# Deploys Qorvex and its integrations to Base Sepolia (84532). Needs .testnet/keys.env (scripts/testnet-keys.sh)
# with a funded deployer. Writes contracts/deployments/base-sepolia.json.
#   RPC_URL         default https://sepolia.base.org (any Base Sepolia RPC, or an anvil fork of it for a rehearsal)
#   ORACLE_MODE     self (default: operator-held oracle set) | chainlink (Chainlink VerifierProxy; needs Data Streams
#                   API credentials for the services, and the first vault is launched from the app)
#   OPERATOR_ADDRESS  optional: your wallet, added as co-owner of the curator Safe
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091
set -a; source "$ROOT/.testnet/keys.env"; set +a
RPC_URL="${RPC_URL:-https://sepolia.base.org}"
export ORACLE_MODE="${ORACLE_MODE:-self}"
[ "$(cast chain-id --rpc-url "$RPC_URL")" = "84532" ] || { echo "RPC is not Base Sepolia (84532)"; exit 1; }
BAL=$(cast balance "$DEPLOYER_ADDRESS" --rpc-url "$RPC_URL")
echo "deployer $DEPLOYER_ADDRESS balance $(cast from-wei "$BAL") ETH"
[ "$BAL" != "0" ] || { echo "fund the deployer first"; exit 1; }
LOG="$ROOT/.testnet/deploy.log"
cd "$ROOT/contracts"
echo "1/3 core protocol + integrations…"
forge script script/DeployTestnet.s.sol --rpc-url "$RPC_URL" --broadcast --slow > "$LOG" 2>&1 || { tail -40 "$LOG"; exit 1; }
grep -E "demo vault|written to" "$LOG" || true
echo "2/3 Morpho Blue market, Morpho Vault V2, Gamma, Arrakis, curator Safe + Zodiac Roles, share classes, legacy passport…"
forge script script/DeployTestnetExtras.s.sol --rpc-url "$RPC_URL" --broadcast --slow >> "$LOG" 2>&1 || { tail -40 "$LOG"; exit 1; }
echo "3/3 Arrakis vault setup…"
forge script script/DeployTestnetExtras.s.sol --sig "arrakisSetup()" --rpc-url "$RPC_URL" --broadcast --slow >> "$LOG" 2>&1 || { tail -40 "$LOG"; exit 1; }
if command -v go >/dev/null 2>&1; then (cd "$ROOT/circuits" && go build -o bin/bridge ./cmd/bridge); fi
echo "done: contracts/deployments/base-sepolia.json (log: .testnet/deploy.log)"
