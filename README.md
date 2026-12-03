# Qorvex
**Curated liquidity on Uniswap v4: hook-enforced mandates, signed intents, alpha-only fees and portable curator passports**

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT) [![Base](https://img.shields.io/badge/Chain-Base-0052FF)](https://base.org) [![Uniswap v4](https://img.shields.io/badge/Uniswap-v4%20Hook-FF007A)](https://docs.uniswap.org/contracts/v4/overview) [![Chainlink](https://img.shields.io/badge/Oracle-Chainlink%20Data%20Streams-375BD2)](https://docs.chain.link/data-streams) [![Reactive Network](https://img.shields.io/badge/Automation-Reactive%20Network-purple)](https://reactive.network) [![Solidity](https://img.shields.io/badge/Solidity-0.8.26-grey)](https://soliditylang.org)

[Live Demo](#demo) · [Demo Video](#demo) · [Docs](#how-it-works)

---

## What is Qorvex?

Qorvex lets professional curators manage concentrated-liquidity vaults on Uniswap v4 under a **published mandate the hook
enforces**. Curators never hold a hot key: they sign EIP-712 **intents** that anyone can submit, and every intent is
checked on-chain against the mandate (range width, frequency, size, slippage, cost) before and after it executes.

An **alpha ledger** benchmarks every vault against simply holding the deposited tokens, so curators are paid only for
beating HODL, never for market beta. Each epoch is written to an **EAS passport** that any vault, allocator or front end
can read. Depositors always exit **ahead of curator capital**, whatever the state of oracles, keepers or the curator.
Prices are gated by a three-way consensus of spot, a spaced in-hook TWAP and a **Chainlink Data Streams** report verified
on-chain, and **Reactive Network** keeps checkpoints, exits and due intents moving with no trusted keeper.

On top of the core vault, Qorvex distributes through **Morpho Vault V2**, migrates positions from Uniswap v3/v4,
Aerodrome, Gamma and Arrakis, nets rebalances against **UniswapX** order flow, offers senior/junior, **Coinbase-verified**
and **Panoptic**-hedged share classes, imports curator history and private backtests with **Brevis**, compiles the
mandate into a **Zodiac Roles** policy for a curator's Safe, and lets vault shares serve as **Morpho Blue** collateral.

**Built for:** Uniswap Hook Incubator Cohort 11 (UHI11) Hookathon
**Integrations:** Uniswap v4 · Chainlink Data Streams · Reactive Network · EAS · Morpho (Vault V2 + Blue) · UniswapX · Coinbase Verifications · Panoptic · Brevis · Zodiac Roles + Safe · Gamma · Arrakis · Base

---

## How It Works

```
Depositor ──deposit/withdraw──► QorvexVault (shares · idle · exit queue · AlphaLedger)
                                     │  one PoolManager.unlock(): remove → swap to ratio → re-add
Curator cold key ─signs intent─► IntentVerifier (EIP-712) ─► mandate pre/post checks (MandateLib)
Anyone / Reactive ─submits──────────────┘                         │
                                                                   ▼
PriceGuard: spot ⇄ hook TWAP ⇄ Chainlink Data Streams report  ──► QorvexHook (vault-only liquidity,
                                                                   exit parity, spaced TWAP, no donations)
Epoch checkpoint ──► fees only on alpha above the high-water mark ──► PassportAttester ──► EAS
Reactive Network RSC ──► checkpoint · processQueue · due intents · price-shock derisk (all public functions)
```

1. **Publish** — a curator launches a vault through `VaultFactory` with a mandate (range bounds, rebalance frequency and
   size, slippage, cost cap, capacity, drawdown, fee, bond, timelock). The pool is initialised at the verified oracle price.
2. **Deposit** — depositors add both tokens pro-rata at the guarded reference price (or zap one token, use Permit2, or
   migrate an existing v3/v4/Aerodrome/Gamma/Arrakis position in one transaction). The HODL basket is recorded.
3. **Intend** — the curator's cold key (EOA, Safe or HSM) signs a `RebalanceIntent`; it is posted to the public relay and
   the on-chain `IntentBoard`.
4. **Execute** — any submitter (keeper, Reactive, the UniswapX filler, anyone) calls `executeIntent`; the vault checks
   the signature, the price consensus and every mandate rule, then removes, swaps and re-adds liquidity in one unlock.
5. **Checkpoint** — each epoch the alpha index E (vault value ÷ HODL value) is updated, fees are minted only on alpha
   above the high-water mark, and the epoch is attested to the curator's EAS passport.
6. **Protect** — a sentinel can derisk to idle, freeze the curator, widen to a safe range, veto changes or slash the bond;
   risk-increasing mandate changes wait out a timelock during which depositors can exit or vote to block them.
7. **Exit** — withdrawals are instant when prices are sane and otherwise queued and served ahead of curator capital, with
   no oracle and no keeper required.

---

## Deployed Contracts

### Base Sepolia (Chain ID: 84532)

Deployed with `scripts/testnet-deploy.sh` (`contracts/script/DeployTestnet.s.sol` + `DeployTestnetExtras.s.sol`); the
full address list is written to `contracts/deployments/base-sepolia.json`.

| Contract | Address |
|---|---|
| QorvexHook | [`0x219D4ddB54b91Ce06617e981CFF5BC7a9A1E7Aa0`](https://sepolia.basescan.org/address/0x219D4ddB54b91Ce06617e981CFF5BC7a9A1E7Aa0) |
| VaultFactory | [`0xdE73fe578e9f84A0f4214B02bca111FCEA98e8a5`](https://sepolia.basescan.org/address/0xdE73fe578e9f84A0f4214B02bca111FCEA98e8a5) |
| QorvexRegistry | [`0x184904a8F1557CdbC12CaaaF4Ba053Fe52D15823`](https://sepolia.basescan.org/address/0x184904a8F1557CdbC12CaaaF4Ba053Fe52D15823) |
| PriceGuard | [`0x0f90b681f35fe9F747c9Ad92B7E1f395aCcd3Fc3`](https://sepolia.basescan.org/address/0x0f90b681f35fe9F747c9Ad92B7E1f395aCcd3Fc3) |
| PassportAttester | [`0xBFd419dFdFC9442cD977b7f2d03E68c42E6cF229`](https://sepolia.basescan.org/address/0xBFd419dFdFC9442cD977b7f2d03E68c42E6cF229) |
| IntentVerifier | [`0xcF967b7e8E9c46d8DB92f7DB8F78fE53dcB0e865`](https://sepolia.basescan.org/address/0xcF967b7e8E9c46d8DB92f7DB8F78fE53dcB0e865) |
| IntentBoard | [`0x77f688f27F88976FA856B09eaEaad5722C092fb3`](https://sepolia.basescan.org/address/0x77f688f27F88976FA856B09eaEaad5722C092fb3) |
| SentinelModule | [`0xb5813fdd7BBfFeF05eAd6670609a3E3d8Fd74236`](https://sepolia.basescan.org/address/0xb5813fdd7BBfFeF05eAd6670609a3E3d8Fd74236) |
| Demo vault (tWETH/tUSDC) | [`0x33896aB47AFd22B818220Dc0A2A2Bfd1Dce89C70`](https://sepolia.basescan.org/address/0x33896aB47AFd22B818220Dc0A2A2Bfd1Dce89C70) |
| QorvexFiller (UniswapX) | [`0x4C1f58F12072048Ace2b2AcC243B6C864f97957e`](https://sepolia.basescan.org/address/0x4C1f58F12072048Ace2b2AcC243B6C864f97957e) |
| MorphoAdapter / CollateralOracle | [`0xF20f23E5cf0Ae8d1AEFa48bc4B40352B899AD92c`](https://sepolia.basescan.org/address/0xF20f23E5cf0Ae8d1AEFa48bc4B40352B899AD92c) / [`0xA7Aea93F6c26aB21F12e5D4902C6CF4b2a62fBE9`](https://sepolia.basescan.org/address/0xA7Aea93F6c26aB21F12e5D4902C6CF4b2a62fBE9) |
| Morpho Vault V2 | [`0x3e0eE4f34913985f314FBCCa46F85F3bB3DdE7D0`](https://sepolia.basescan.org/address/0x3e0eE4f34913985f314FBCCa46F85F3bB3DdE7D0) |
| MigrationRouter | [`0xCE5CF224E63f4e303ACaECeeA64568AA5E2dA92D`](https://sepolia.basescan.org/address/0xCE5CF224E63f4e303ACaECeeA64568AA5E2dA92D) |
| Curator Safe (Zodiac Roles) | [`0x201efdE967929faf7bccF95a6E48503049c9645d`](https://sepolia.basescan.org/address/0x201efdE967929faf7bccF95a6E48503049c9645d) |
| Test WETH / Test USDC | [`0x949Ac775df848c8aC0E5f18706f4314566903841`](https://sepolia.basescan.org/address/0x949Ac775df848c8aC0E5f18706f4314566903841) / [`0xa7EAA1EBa141d963bB4D01f300167faEb2Dbe046`](https://sepolia.basescan.org/address/0xa7EAA1EBa141d963bB4D01f300167faEb2Dbe046) |

Official Base Sepolia contracts Qorvex uses (from the protocols' docs repositories, checked on-chain):

| Contract | Address |
|---|---|
| Uniswap v4 PoolManager | `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408` |
| Uniswap v4 PositionManager | `0x4b2c77d209d3405f41a037ec6c77f7f5b8e2ca80` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| EAS / SchemaRegistry (predeploys) | `0x4200000000000000000000000000000000000021` / `…0020` |
| Chainlink Data Streams VerifierProxy | `0x8Ac491b7c118a0cdcF048e0f707247fD8C9575f9` |
| Coinbase Verifications AttestationIndexer | `0xd147a19c3B085Fb9B0c15D2EAAFC6CB086ea849B` |
| Morpho Blue | `0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb` |
| Uniswap v3 Factory / NPM / SwapRouter02 | `0x4752ba5D…aD24` / `0x27F971cb…faA2` / `0x94cC0AaC…2bc4` |
| Safe 1.3.0 L2 / Zodiac Roles v2.1 mastercopy | `0x3E5c6364…D36E` / `0x9646fDAD…D337` |

---

## Partner Integrations

### Uniswap v4

| File | Integration |
|---|---|
| `contracts/src/QorvexHook.sol` | Implements `IHooks` with 6 permission flags (`beforeInitialize`, `afterInitialize`, `beforeAddLiquidity`, `beforeRemoveLiquidity`, `beforeSwap`, `beforeDonate`), no return deltas. Only the factory initialises pools, only registered vaults add/remove liquidity, curator-tagged removals revert while depositor exits are pending (exit parity), `beforeSwap` writes a 60 s-spaced TWAP, donations revert. |
| `contracts/src/vault/QorvexVault.sol` | Implements `IUnlockCallback`: one `poolManager.unlock()` removes liquidity, swaps to the target ratio on the governance-allowed venue pool and re-adds; uses `StateLibrary`, `TickMath`, `TransientStateLibrary`. |
| `contracts/script/lib/QorvexDeployment.sol` | Mines the hook address for its permission flags (`HookMiner` + CREATE2 deployer). |
| `contracts/src/migration/MigrationRouter.sol` | Migrates v4 `PositionManager` positions (`BURN_POSITION` + `TAKE_PAIR`), v3/Aerodrome NFTs and Gamma/Arrakis shares into a vault in one transaction. |

**Verify:** `forge test --match-contract HookAndGuardTest -vvv` (factory-only pools, vault-only liquidity, donation rejection, TWAP), `forge test --match-test test_exitParity -vvv` (exit parity, incl. the hook rejecting curator removals while depositors wait) and `forge test --match-contract VaultIntentTest -vvv` (signed-intent rebalance in one unlock).

---

### Chainlink Data Streams

| File | Integration |
|---|---|
| `contracts/src/PriceGuard.sol` | Verifies v3 reports through Chainlink's `VerifierProxy` (fees in LINK or native), stores the latest verified price, and requires spot, hook TWAP and the report to agree before deposits, rebalances and fee settlement. Exits use an oracle-free spot/TWAP check. |
| `packages/sdk/src/datastreams.ts` | `DataStreamsApiClient` (REST + HMAC) for live reports; `LocalDonSigner` produces reports in the identical on-chain format for local chains and the operator-held testnet oracle set. |
| `contracts/test/utils/DataStreamsSigner.sol` | Signs reports exactly as Chainlink's llo-feeds v0.3.0 `Verifier` checks them. |

**Verify:** `forge test --match-contract HookAndGuardTest -vvv` runs the real `Verifier`/`VerifierProxy` code (forged, stale, older and disagreeing reports are rejected).

---

### Reactive Network

| File | Integration |
|---|---|
| `contracts/src/reactive/QorvexReactive.sol` | Reactive Smart Contract: subscribes to the CRON topic, `IntentBoard.IntentPosted` and the Qorvex pool's `Swap` events on the origin chain; emits `Callback` for checkpoints, queue processing, due intents and price-shock derisk. |
| `contracts/src/reactive/QorvexCallback.sol` | Destination callback (`AbstractCallback`) that relays to the vault's public functions and the sentinel's re-checked `triggerDerisk`. |
| `contracts/src/reactive/IntentBoard.sol` | On-chain mirror of signed intents so Reactive can submit them with no off-chain keeper. |
| `contracts/script/DeployReactive.s.sol` | Deploys the callback on Base and the RSC on Reactive. |

**Verify:** `forge test --match-contract ReactiveTest -vvv` (react → callback payload → vault, in ReactVM mode).

---

### EAS (Ethereum Attestation Service)

| File | Integration |
|---|---|
| `contracts/src/PassportAttester.sol` | Registers the passport schema on the `SchemaRegistry` predeploy, attests one epoch per vault (chained per curator with `refUID`), computes tiers, backfills if EAS was down, and is an open standard: governance-approved writers (other hooks) attest into the same schema. |

**Verify:** `forge test --match-contract VaultCheckpointTest -vvv` and `forge test --match-contract PassportOpenStandardTest -vvv`.

---

### Morpho (Vault V2 and Blue)

| File | Integration |
|---|---|
| `contracts/src/adapters/MorphoAdapter.sol` | Morpho Vault V2 `IAdapter`: allocate zaps the single asset into a vault, deallocate redeems and zaps back, `realAssets()` values shares at the reference price minus a haircut; optional passport-tier gate. |
| `contracts/src/lending/CollateralOracle.sol` | Morpho Blue `IOracle` so vault shares are lending collateral, priced at the guarded reference price minus a haircut. |

**Verify:** `forge test --match-contract MorphoAdapterTest -vvv` (real VaultV2) and `forge test --match-contract CollateralOracleTest -vvv` (real Morpho Blue market).

---

### UniswapX

| File | Integration |
|---|---|
| `contracts/src/netting/QorvexFiller.sol` | `IReactorCallback` filler: crosses a vault's rebalance swap against UniswapX orders (`fillNetted`, rebate floor enforced by the vault) or routes orders through the Qorvex pool (`fillViaPool`). |
| `packages/sdk/src/uniswapx.ts`, `services/src/orders.ts` | ExclusiveDutchOrder building, Permit2 witness signing, order book and filler service. |

**Verify:** `forge test --match-contract NettingFillerTest -vvv` (real `ExclusiveDutchOrderReactor` + Permit2).

---

### Coinbase Verifications

| File | Integration |
|---|---|
| `contracts/src/classes/CoinbaseVerifiedGate.sol` | Reads Coinbase's `AttestationIndexer` and the EAS predeploy; the verified senior class token can only be held by wallets with a live "Verified Account" attestation. |

**Verify:** `forge test --match-contract VerifiedSeniorTest -vvv` (Coinbase's real indexer).

---

### Panoptic

| File | Integration |
|---|---|
| `contracts/src/classes/HedgeModule.sol` | Hedged share class: shorts deep in-the-money calls on the pair's Panoptic pool (`mintOptions`/`burnOptions`), margined in both CollateralTrackers, sized to offset the class's token0 exposure. |

**Verify:** `forge test --match-contract HedgedClassTest -vvv` (real Panoptic v1).

---

### Brevis

| File | Integration |
|---|---|
| `contracts/src/brevis/TrackRecordImporter.sol` | `BrevisApp` crediting a proven historical record to the curator's passport. |
| `contracts/src/brevis/BacktestVerifier.sol` | `BrevisAppZkOnly` storing private ZK backtest results (strategy hidden behind a commitment). |
| `circuits/trackrecord`, `circuits/backtest` | Brevis SDK app circuits; `circuits/cmd/bridge` delivers outputs locally after checking the circuit constraints. |

**Verify:** `cd circuits && go test ./...` and `forge test --match-contract PassportOpenStandardTest -vvv`.

---

### Zodiac Roles + Safe

| File | Integration |
|---|---|
| `packages/sdk/src/zodiac.ts` | Compiles a mandate into a Zodiac Roles v2.1 permission set for a curator's Safe-held Uniswap v3 positions (plus Safe Transaction Builder export and a per-rule coverage report). |
| `contracts/src/zodiac/MandateRolesCondition.sol` | Roles custom condition for the mandate's relative rules (range width and centring vs TWAP, liquidity moved, swap size vs depth, slippage). |

**Verify:** `forge test --match-contract ZodiacRolesTest -vvv` (the SDK-compiled policy applied through a real Safe to real Roles v2.1.1).

---

### Base

| File | Integration |
|---|---|
| `contracts/script/DeployTestnet.s.sol`, `DeployTestnetExtras.s.sol` | Base Sepolia deployment against the official Uniswap, Permit2, EAS, Chainlink, Coinbase, Morpho, Safe and Zodiac contracts. |
| `contracts/script/DeployBase.s.sol` | Base mainnet deployment; hands ownership to the governance timelock. |

**Verify:** `RPC_URL=<base-sepolia-fork> scripts/testnet-deploy.sh` rehearses the full deployment against Base Sepolia state.

---

## Tech Stack

| Layer | Technology |
|---|---|
| Hook | Uniswap v4 (`beforeInitialize`, `afterInitialize`, `beforeAddLiquidity`, `beforeRemoveLiquidity`, `beforeSwap`, `beforeDonate`) |
| Chain | Base / Base Sepolia (chain ID 84532) |
| Oracle | Chainlink Data Streams (v3 reports verified on-chain) |
| Automation | Reactive Network RSC |
| Contracts | Solidity 0.8.26 · Foundry |
| ZK | Brevis SDK (Go, gnark) |
| SDK & services | TypeScript · viem · Hono · SQLite |
| Frontend | React 18 · TypeScript · Vite · wagmi |

---

## Quick Start

**Prerequisites:** Foundry ≥ 1.0 · Node.js 22.5+ · Go ≥ 1.22 (optional, for the Brevis bridge)

```bash
git clone --recurse-submodules https://github.com/Jayy4rl/Qorvex-v1.git && cd Qorvex-v1
npm install && (cd contracts && npm install && forge build)

# Local chain with every integration, plus the services on :8787
./scripts/local-up.sh

# Frontend
npm run dev:app
# Open http://localhost:5173 and connect a labelled dev account
```

### Base Sepolia

```bash
./scripts/testnet-keys.sh       # generates operator accounts into .testnet/keys.env; fund the deployer it prints
./scripts/testnet-deploy.sh     # deploys everything, writes contracts/deployments/base-sepolia.json
./scripts/testnet-services.sh   # indexer, relay, keeper, filler, price pusher, faucet on :8787
VITE_RPC_URL=https://sepolia.base.org npm run dev:app
```

### Testing

```bash
cd contracts && forge test            # 153 tests, 23 suites
npm test -w @qorvex/sdk               # 21 tests
cd circuits && go test ./...          # Brevis circuits
cd services && npx tsx test/e2e.ts    # 34 end-to-end checks (needs ./scripts/local-up.sh running)
```

A full `forge build` compiles under via-IR and needs ~14 GB for one compiler process; on smaller machines build test
files one at a time (`forge build test/X.t.sol`) before `forge test`.

---

## Project Structure

```
Qorvex-v1/
├── contracts/
│   ├── src/
│   │   ├── QorvexHook.sol            v4 hook — vault-only liquidity, exit parity, spaced TWAP, no donations
│   │   ├── vault/                    QorvexVault core + Extension / Admin / Flows modules (beacon proxy)
│   │   ├── QorvexRegistry.sol        mandates, timelocked changes, vetoes, class modules
│   │   ├── IntentVerifier.sol        EIP-712 intents + submitter tips (EOA and ERC-1271)
│   │   ├── PriceGuard.sol            spot ⇄ TWAP ⇄ Chainlink Data Streams consensus
│   │   ├── PassportAttester.sol      EAS passports, tiers, open passport standard
│   │   ├── VaultFactory.sol          pool + vault creation
│   │   ├── governance/               ProtocolConfig, MandateVoting
│   │   ├── sentinel/                 SentinelModule
│   │   ├── reactive/                 Reactive RSC, callback, IntentBoard
│   │   ├── adapters/ lending/        Morpho Vault V2 adapter, Morpho Blue CollateralOracle
│   │   ├── classes/                  tranches, Coinbase-verified gate, Panoptic HedgeModule
│   │   ├── netting/                  UniswapX filler
│   │   ├── brevis/                   track-record importer, ZK backtest verifier
│   │   ├── zodiac/                   MandateRolesCondition
│   │   └── migration/                v3 / v4 / Aerodrome / Gamma / Arrakis migration
│   ├── script/                       DeployLocal(+Extras), DeployTestnet(+Extras), DeployBase, DeployReactive
│   └── test/                         unit, integration, invariant suites; fixtures for pinned third-party code
├── packages/sdk/                     ABIs, intents, pre-flight, math mirror, backtester, UniswapX, Zodiac compiler
├── services/                         indexer + API, relay, keeper, filler, monitoring, market simulator
├── circuits/                         Brevis circuits + local bridge
├── app/                              depositor, curator, sentinel, allocator, swap, lending, governance views
└── scripts/                          local and testnet runners, ABI export, fixture builder
```

---

## Key Features

| Feature | Description |
|---|---|
| Hook-enforced mandates | Range bounds, rebalance frequency and size, slippage, cost cap and capacity are checked on-chain for every intent; violations are recorded against the curator's passport. |
| Keyless signed intents | Curators sign EIP-712 intents with a cold key (EOA, Safe or HSM); anyone can submit; nonces, validity windows and domain separation prevent replay. |
| Alpha-only fees | The alpha index benchmarks the vault against HODL of the deposited tokens; fees accrue only on alpha above a high-water mark. |
| Exit parity | Depositor exits are served ahead of curator capital; the hook blocks curator-tagged removals while depositor exits are pending; exits never need the oracle or a keeper. |
| Three-way price guard | Deposits, rebalances and fee settlement require spot, the spaced in-hook TWAP and a verified Chainlink Data Streams report to agree. |
| Portable EAS passports | Every epoch is attested on EAS, chained per curator, with tiers that gate capacity; other hooks can write to the same standard. |
| Sentinel and governance | Bounded derisk, freeze, safe-range widening, veto, slashing and curator replacement; timelocked risk-increasing changes with depositor voting. |
| Distribution | Morpho Vault V2 adapter, one-transaction migrations, UniswapX netting and routing, submitter tips. |
| Share classes | Senior/junior tranches, Coinbase-verified senior, Panoptic-hedged class. |
| Network features | Brevis track-record import and private ZK backtests, Zodiac Roles compiler, shares as Morpho Blue collateral. |

---

## Demo

### Local (every integration, no wallet setup)

1. `./scripts/local-up.sh`, then `npm run dev:app` and open http://localhost:5173
2. Connect the **Depositor** dev account → **Explore vaults** → deposit (Permit2 or zap); watch the curator bot's intent execute
3. Sidebar **+1 day** → the epoch checkpoints; the vault page shows E, the HODL basket and the EAS attestation
4. **Curator console** → sign an intent with a tip, check the pre-flight against the mandate; **Safe policy (Zodiac)** → compile and apply the mandate; **Track record (Brevis)** → import a proven history
5. **Vault page** → deposit into the senior / junior / verified / hedged classes; object to a queued mandate change
6. **Swap (UniswapX)** → sign an order and watch the filler net or route it; **Borrow against shares** → Morpho Blue
7. **Sentinel** → derisk, freeze, veto, slash; then withdraw — the exit still works

### Base Sepolia

Run the [Base Sepolia](#base-sepolia) steps and point the app at the services; connect any wallet on Base Sepolia and use
the sidebar faucet for test tokens. Demo video: _to be recorded_.

---

## Roadmap

- **Launch gates (PRD §13):** two independent audits plus a competitive audit, capped deposits and a small curator cohort
- **Live oracle:** Chainlink Data Streams API credentials for the price pusher; Reactive deployment on mainnet
- **Brevis:** proofs through Brevis' gateway (verification-key hashes registered on the importer and backtest verifier)
- **Metrics:** success-metric dashboard (alpha delivered, exit latency, rebalance cost per $ TVL, passport reads)
- **Benchmark research:** HODL vs a continuously rebalanced 50/50 benchmark that also nets out LVR

---

## License

[MIT](https://opensource.org/licenses/MIT)

Built for the Uniswap Hook Incubator Cohort 11 (UHI11) Hookathon
