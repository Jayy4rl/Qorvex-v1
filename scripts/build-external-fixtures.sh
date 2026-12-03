#!/usr/bin/env bash
# Rebuilds the third-party contract artifacts in contracts/test/fixtures/ from the pinned submodules.
#
# Panoptic v1 (solc 0.8.26, legacy pipeline, external libraries), Gamma's Hypervisor (solc 0.7.6, OpenZeppelin 3.4)
# and Zodiac Roles v2.1.1 + Safe 1.3.0 (solc 0.8.21)
# cannot share the main Foundry project's compiler settings (via-IR, OZ 5), so each is compiled with its own settings
# and the tests deploy the resulting bytecode with vm.deployCode. Panoptic's external libraries are linked at fixed
# addresses (Panoptic 0xa11c*, Roles 0xa33c*); the tests place the library code there with vm.etch.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
C="$ROOT/contracts"
TMP="$(mktemp -d)"
N="$C/node_modules"
trap 'rm -rf "$TMP"' EXIT

extract() { # <artifact> <dest>
  node -e "const a=require(process.argv[1]);if(a.bytecode.object.includes('__\$'))throw new Error('unlinked '+process.argv[1]);require('fs').writeFileSync(process.argv[2],JSON.stringify({abi:a.abi,bytecode:{object:a.bytecode.object}}))" "$1" "$2"
}

echo "== Panoptic v1"
mkdir -p "$C/test/fixtures/panoptic"
(
  cd "$C/lib/panoptic-v1-core"
  FOUNDRY_PROFILE=prod forge build --offline --use 0.8.26 --optimizer-runs 200 --out "$TMP/pano" --cache-path "$TMP/pano-cache" \
    --libraries contracts/libraries/InteractionHelper.sol:InteractionHelper:0x00000000000000000000000000000000000a11c1 \
    --libraries contracts/libraries/PanopticMath.sol:PanopticMath:0x00000000000000000000000000000000000a11c2 \
    --libraries contracts/libraries/FeesCalc.sol:FeesCalc:0x00000000000000000000000000000000000a11c3 \
    --libraries contracts/types/PositionBalance.sol:PositionBalanceLibrary:0x00000000000000000000000000000000000a11c4 \
    contracts/SemiFungiblePositionManager.sol contracts/PanopticFactory.sol contracts/PanopticPool.sol contracts/CollateralTracker.sol
  rm -f foundry.lock
)
for p in SemiFungiblePositionManager PanopticFactory PanopticPool CollateralTracker InteractionHelper PanopticMath FeesCalc; do
  extract "$TMP/pano/$p.sol/$p.json" "$C/test/fixtures/panoptic/$p.json"
done
extract "$TMP/pano/PositionBalance.sol/PositionBalanceLibrary.json" "$C/test/fixtures/panoptic/PositionBalanceLibrary.json"

echo "== Gamma Hypervisor"
mkdir -p "$C/test/fixtures/gamma" "$TMP/gamma"
cp -r "$C/lib/hypervisor/contracts" "$TMP/gamma/src"
cat > "$TMP/gamma/foundry.toml" <<EOF
[profile.default]
src = "src"
out = "out"
libs = []
offline = true
optimizer = true
optimizer_runs = 200
evm_version = "istanbul"
remappings = [
  "@openzeppelin/contracts/=$C/node_modules/oz-solc07/",
  "@uniswap/v3-core/=$C/node_modules/@uniswap/v3-core/",
  "@uniswap/v3-periphery/=$C/node_modules/@uniswap/v3-periphery/",
]
allow_paths = ["$C/node_modules"]
EOF
(cd "$TMP/gamma" && forge build --use 0.7.6 src/HypervisorFactory.sol)
for p in HypervisorFactory Hypervisor; do
  extract "$TMP/gamma/out/$p.sol/$p.json" "$C/test/fixtures/gamma/$p.json"
done
echo "== Zodiac Roles v2.1.1 (zodiac-roles-sdk-v4.2.0 tag) + Safe 1.3.0"
mkdir -p "$C/test/fixtures/zodiac" "$TMP/roles/src"
cp -r "$C/lib/zodiac-roles-v2/packages/evm/contracts" "$TMP/roles/src/roles"
rm -rf "$TMP/roles/src/roles/test"
cat > "$TMP/roles/src/Safe.sol" <<'EOF'
// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity >=0.7.0 <0.9.0;
import "@gnosis.pm/safe-contracts/contracts/GnosisSafe.sol";
import "@gnosis.pm/safe-contracts/contracts/proxies/GnosisSafeProxyFactory.sol";
EOF
cat > "$TMP/roles/foundry.toml" <<EOF
[profile.default]
src = "src"
out = "out"
libs = []
offline = true
optimizer = true
optimizer_runs = 100
evm_version = "shanghai"
remappings = [
  "@gnosis.pm/safe-contracts/=$N/roles-safe-contracts/",
  "@gnosis.pm/zodiac/=$N/roles-zodiac/",
  "@openzeppelin/contracts/=$N/roles-oz/",
  "@openzeppelin/contracts-upgradeable/=$N/roles-oz-upgradeable/",
]
allow_paths = ["$N"]
EOF
(cd "$TMP/roles" && forge build --use 0.8.21 \
  --libraries src/roles/Integrity.sol:Integrity:0x00000000000000000000000000000000000a33c1 \
  --libraries src/roles/packers/Packer.sol:Packer:0x00000000000000000000000000000000000a33c2 \
  src/roles/Roles.sol src/Safe.sol)
for p in Roles Integrity Packer GnosisSafe GnosisSafeProxyFactory; do
  extract "$TMP/roles/out/$p.sol/$p.json" "$C/test/fixtures/zodiac/$p.json"
done
extract "$TMP/roles/out/GnosisSafeProxy.sol/GnosisSafeProxy.json" "$C/test/fixtures/zodiac/GnosisSafeProxy.json"
echo "fixtures written to contracts/test/fixtures/"
