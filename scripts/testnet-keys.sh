#!/usr/bin/env bash
# Generates the Base Sepolia operator accounts into .testnet/keys.env (gitignored; never commit it).
#   deployer      deploys and owns the testnet contracts (governance/sentinel/treasury on testnet)
#   curator       operator of the demo vault (also owner of its curator Safe)
#   curator key   the vault's cold signing key (signs intents; the demo curator bot uses it)
#   keeper        services: price pushes, checkpoints, intents, UniswapX filler operator
#   market        services: market simulator, test-token faucet
#   brevis        services: local Brevis bridge (registered as the testnet BrevisRequest)
#   oracle 1-4    the operator-held oracle set (ORACLE_MODE=self) that signs Data Streams-format reports
# Only the deployer needs funding: the deploy script sends gas to the others.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/.testnet/keys.env"
mkdir -p "$ROOT/.testnet"
chmod 700 "$ROOT/.testnet"
if [ -f "$OUT" ]; then
  echo "$OUT already exists; not overwriting. Delete it to generate new accounts."
else
  new() { cast wallet new --json | node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const j=JSON.parse(s);const w=(Array.isArray(j)?j:j.data)[0];console.log(w.private_key+' '+w.address)})"; }
  {
    echo "# Qorvex Base Sepolia operator keys — generated $(date -u +%FT%TZ). Testnet only. Keep private."
    for role in DEPLOYER CURATOR CURATOR_SIGNING KEEPER MARKET BREVIS_BRIDGE ORACLE_1 ORACLE_2 ORACLE_3 ORACLE_4; do
      read -r pk addr <<<"$(new)"
      case $role in ORACLE_*) echo "${role/ORACLE_/ORACLE_KEY_}=$pk"; echo "${role}_ADDRESS=$addr";; *) echo "${role}_KEY=$pk"; echo "${role}_ADDRESS=$addr";; esac
    done
  } > "$OUT"
  chmod 600 "$OUT"
  # shellcheck disable=SC1090
  source "$OUT"
  echo "ORACLE_SIGNER_KEYS=$ORACLE_KEY_1,$ORACLE_KEY_2,$ORACLE_KEY_3,$ORACLE_KEY_4" >> "$OUT"
  echo "wrote $OUT"
fi
# shellcheck disable=SC1090
source "$OUT"
echo "deployer:      $DEPLOYER_ADDRESS   <- fund with ~0.05 Base Sepolia ETH (e.g. a Base Sepolia faucet)"
echo "curator:       $CURATOR_ADDRESS"
echo "curator key:   $CURATOR_SIGNING_ADDRESS"
echo "keeper:        $KEEPER_ADDRESS"
echo "market/faucet: $MARKET_ADDRESS"
echo "brevis bridge: $BREVIS_BRIDGE_ADDRESS"
