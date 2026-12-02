# Qorvex

Curated liquidity on Uniswap v4. Professional curators manage concentrated-liquidity vaults under a **published,
hook-enforced mandate**; they act only through **signed intents** that anyone can submit; an **alpha ledger**
pays them only for beating a HODL benchmark; every epoch is written to an **EAS passport**; and depositors always
exit **ahead of curator capital**.

This repository implements the UHI11 Hookathon PRD (*Qorvex: Product Requirements Document*, Nov 30 2026) across
all four releases: the core vault (1); EAS passports, the Morpho Vault V2 adapter, migration from Uniswap v3/v4,
Aerodrome Slipstream, Gamma and Arrakis V2, the UniswapX filler and submitter tips (2); netting, senior/junior
tranches, the Coinbase-verified senior class, the Panoptic-hedged class and depositor voting (3); Brevis track-record
import and private ZK backtests, the open passport standard, the mandate → Zodiac Roles compiler and vault shares as
Morpho Blue collateral (4). See [`docs/REPORT.md`](docs/REPORT.md) for the feature-by-feature status, test evidence
and open limitations.

```
contracts/   Foundry project: hook, vault, policy and edge contracts, tests, deploy scripts
packages/sdk TypeScript SDK: ABIs, EIP-712 intents + tips, mandate pre-flight, math mirror, backtester, Data Streams,
             UniswapX orders, mandate → Zodiac Roles compiler
services/    Off-chain layer (holds no funds): indexer + API, intent relay, keeper, price pusher, monitoring,
             UniswapX order book + filler, share-class upkeep, local Coinbase/Brevis stand-ins
circuits/    Brevis app circuits (track-record import, private backtest) + local bridge (Go)
app/         React app: depositor, curator console, sentinel, allocator, swap, lending, governance views
scripts/     ABI export, third-party fixture build, one-command local stack
```

## Architecture

```
 Off-chain (no funds)   Depositor app · Curator console + SDK · Intent relay · Keeper/submitter · Indexer/API · Monitoring
                                        │ signed intents, deposits, triggers
 On-chain (Base)        Policy: QorvexRegistry · IntentVerifier · PriceGuard        Edge: VaultFactory · PassportAttester
                        QorvexVault (beacon proxy) = core + Extension + Admin       MorphoAdapter · MigrationRouter
                          shares · idle · exit queue · AlphaLedger · Capacity        SentinelModule · IntentBoard
                        QorvexHook (immutable): vault-only liquidity, exit parity, spaced TWAP, no donations
                                        │ unlock + callbacks, prices, attestations, capital
 External               Uniswap v4 PoolManager · Chainlink Data Streams · Reactive Network · EAS · Morpho Vault V2 · Uniswap v3/Aerodrome
```

Every path that moves funds ends in a contract check:

| Contract | Role (PRD §5–6) |
|---|---|
| `QorvexHook` | 5 callbacks, no return deltas, static fee. Only the factory can initialise a pool; only registered vaults can add/remove liquidity; curator-tagged removals revert while depositor exits are pending; `beforeSwap` writes a 60 s–spaced TWAP; `beforeDonate` reverts. |
| `QorvexVault` (+ `QorvexVaultExtension`, `QorvexVaultAdmin`) | ERC-20 shares (Standard class), internally tracked idle balances, pro-rata deposits at the reference price, HODL basket + alpha index E, high-water-mark fees minted as shares (10 % to the treasury), exit queue served ahead of curator capital, signed-intent rebalance in one PoolManager unlock (remove → swap to exact ratio → re-add), sentinel/dead-man actions, curator bond. Split into a core + two delegatecall modules sharing one storage layout to stay under EIP-170. Vaults are BeaconProxies (logic upgradeable behind the governance timelock; hook immutable). |
| `QorvexRegistry` | Mandates, curator, signing key, sentinel. Risk-reducing changes apply at once; anything else waits for the vault timelock and can be vetoed; fees settle at the old rate before a fee change. |
| `IntentVerifier` | EIP-712 domain `Qorvex/1`, EOA + ERC-1271 signatures, unordered nonces consumable only by the named vault. |
| `PriceGuard` | Spot vs hook TWAP vs Chainlink Data Streams report (verified through Chainlink's `VerifierProxy`, fees paid in LINK or native). Reference price = TWAP while it agrees with the oracle. Oracle-free `spotTwap` for exits. |
| `PassportAttester` | EAS schema registered at deploy; one attestation per epoch per vault, chained per curator (`refUID`); tier = f(epochs, TVL-weighted epoch alpha, current drawdown); backfill if EAS is down. |
| `VaultFactory` | Creates the pool (initialised at the verified oracle price) and the vault; `isVault` flag. |
| `MorphoAdapter` | Morpho Vault V2 `IAdapter`: allocate zaps the single asset in, deallocate redeems and zaps back, `realAssets()` = shares at the reference price minus a haircut (never reverts), optional passport-tier gate. |
| `MigrationRouter` | One-transaction migration of Uniswap v3 / Aerodrome Slipstream NFTs and Uniswap v4 PositionManager positions. |
| `SentinelModule` | The sentinel role: owner actions (derisk, freeze, widen, veto, slash, replacement) and Reactive-triggered derisk re-checked on-chain. |
| `QorvexReactive` / `QorvexCallback` / `IntentBoard` | Reactive Network CRON checkpoints, queue processing, due-intent submission and price-shock triggers; every relayed call is also public. |

## Quick start (local, everything real except the chain)

Requirements: Foundry ≥ 1.0 (forge/anvil/cast), Node 22.5+ (uses `node:sqlite`), Go ≥ 1.22 (optional: the local
Brevis bridge; without it the Brevis features are disabled).

```bash
git clone --recurse-submodules <repo> && cd Qorvex-v1
```

```bash
npm install
```

```bash
cd contracts && npm install && forge build && cd ..
```

```bash
./scripts/local-up.sh
```

```bash
npm run dev:app
```

`local-up.sh` starts anvil, runs `script/DeployLocal.s.sol` and `script/DeployLocalExtras.s.sol`, builds the Brevis
bridge and starts the services on `:8787`. The extras add a Morpho Blue market against vault shares, Gamma and Arrakis
V2 vaults holding liquidity to migrate, a curator Safe with Zodiac Roles v2.1, share-class modules on the demo vault
and a second passport deployment (the import source). The local
deployment contains the real Uniswap v4 PoolManager/PositionManager, Permit2, EAS, Chainlink's Data Streams
`Verifier`/`VerifierProxy` (configured with a local oracle set standing in for the DON), Uniswap v3 + SwapRouter02
(published artifacts), UniswapX's ExclusiveDutchOrderReactor, Panoptic v1, Coinbase's AttestationIndexer, Morpho
Vault V2 and a deep vanilla WETH/USDC v4 pool as swap venue, plus a first curator vault. The
services then run a market simulator (random-walk trading that pays LP fees), the keeper (Data Streams-format
reports, due intents, checkpoints, queue processing) and a demo curator strategy bot built on the SDK.

Open http://localhost:5173 and connect one of the labelled dev accounts (Depositor, Curator, Curator signing key,
Sentinel, Allocator). The sidebar has **+1h / +1 day** buttons (epochs are 24 h) and a faucet. Stop with
`./scripts/local-down.sh`.

## Tests

```bash
cd contracts && forge test
```

153+ tests across 23+ suites: hook permissions, price guard (real Chainlink verifier, forged/stale reports),
deposits (pro-rata, Permit2, zap, capacity, donations), intents (EIP-712, ERC-1271, replay, tampering, every
mandate rule, rejection recording), withdrawals and exit parity (instant, queued, curator junior, hook-level
enforcement, oracle outage), checkpoints (alpha-only fees, high-water mark, EAS attestation chaining, no fee on
beta), sentinel/dead-man/slashing, registry timelocks/vetoes/fee settlement, Morpho Vault V2 allocate/deallocate,
Uniswap v3 and v4 migrations, Reactive react→callback end to end, library fuzzing, and a stateful invariant suite
(solvency, high-water mark monotonic, only-vault liquidity, escrow accounting). Release 3/4 suites run against
the real third-party code: depositor voting and tips, tranches, UniswapX netting (ExclusiveDutchOrderReactor +
Permit2), the verified senior class (Coinbase AttestationIndexer), the hedged class (Panoptic v1), Gamma and Arrakis V2
migrations, Morpho Blue lending against shares, open passport + Brevis apps, and the SDK-compiled Zodiac policy on
Roles v2.1.1 + Safe 1.3.0.

```bash
npm test -w @qorvex/sdk
```

```bash
cd circuits && go test ./...
```

```bash
cd services && npx tsx test/e2e.ts
```

The E2E script (needs `local-up.sh` running) drives the live stack: Permit2 deposit → bot intent → fees →
checkpoint + EAS attestation → withdrawal → v3 migration → Morpho allocation → share classes (incl. Coinbase
verification and the hedged class) → Morpho Blue borrow → Gamma/Arrakis migration → UniswapX fill → Zodiac policy →
Brevis import + ZK backtest → depositor vote blocks a change → tipped intent → mandate change + veto → derisk →
full exit, and checks the indexer, portfolio, passport and alert APIs.

## Deploying to Base

1. Fill the Base section of `.env.example` (PoolManager, Data Streams VerifierProxy and feed id, tokens, governance
   timelock, treasury, sentinel owner). Verify every external address against the official docs.
2. `forge script script/DeployBase.s.sol --rpc-url base --broadcast --verify` — deploys and wires everything,
   registers the EAS schema on the predeploy, sets the feed and swap venue, then transfers ownership of
   config/guard/passport/beacon to governance (Ownable2Step: governance accepts through its timelock).
3. Reactive Network: `DeployCallback` on Base (then `SentinelModule.setTrigger(callback, true)`), and
   `DeployReactiveContract` on Reactive (fund it with REACT). See `script/DeployReactive.s.sol`.
4. Services: `PRICE_MODE=chainlink` with `DATA_STREAMS_API_KEY/SECRET`, `KEEPER_PRIVATE_KEY`, `DEPLOYMENT` pointing
   at the Base deployment file. The keeper is optional: Reactive and anyone else can call the same functions.

## Third-party fixtures

Panoptic v1, Gamma, Arrakis V2, Zodiac Roles v2.1.1 and Safe 1.3.0 need compiler settings the main Foundry project
cannot share; their linked artifacts are committed under `contracts/test/fixtures/` and rebuilt from the pinned
submodules with:

```bash
./scripts/build-external-fixtures.sh
```

## Regenerating ABIs

```bash
npm run abis
```

## Security

Not audited. The PRD requires two independent audits plus a competitive audit before uncapped deposits; launch
with per-vault caps (`maxTvl`, passport tiers). See `docs/REPORT.md` for the threat-by-threat mitigation map and
known limitations.
