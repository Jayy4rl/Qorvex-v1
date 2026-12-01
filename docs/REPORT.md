# Qorvex — implementation report

Source of truth: *Qorvex: Product Requirements Document* (UHI11 Hookathon, Nov 30 2026). This report maps the PRD
to what is built, how it was verified, the decisions taken where the PRD left details open, and what remains.

## 1. Status by release

| Release (PRD §13) | Component | Status |
|---|---|---|
| **1 · Core vault** | QorvexHook (5 callbacks, vault-only liquidity, exit parity, spaced TWAP, donation rejection) | ✅ built + tested |
| | QorvexVault: shares, internal idle accounting, exit queue, AlphaLedger, CapacityController | ✅ |
| | QorvexRegistry (timelocked mandates, veto, key rotation, curator replacement) | ✅ |
| | IntentVerifier (EIP-712, EOA + ERC-1271, nonces) | ✅ |
| | PriceGuard (spot + hook TWAP + Chainlink Data Streams verified on-chain) | ✅ (local DON; Base needs credentials) |
| | VaultFactory (canonical hook, pool at oracle price, `isVault`) | ✅ |
| | Signed-intent rebalance in one PoolManager unlock | ✅ |
| | Alpha-only performance fee, high-water mark, protocol share | ✅ |
| | Sentinel: derisk, bounded freeze, safe-range widening, dead-man trigger, veto, slashing | ✅ |
| | Reactive liveness (CRON checkpoints, due intents, price-move triggers) | ✅ contracts + tests; not deployed to Reactive |
| | Depositor app, curator console + SDK, intent relay, indexer, monitoring | ✅ |
| **2 · Distribution** | PassportAttester on EAS (chained attestations, tiers, backfill) | ✅ |
| | MorphoAdapter (Morpho Vault V2 `IAdapter`, tier gate, haircut valuation) | ✅ tested against real VaultV2 |
| | MigrationRouter (Uniswap v3, Uniswap v4, Aerodrome Slipstream ABI) | ✅ v3 + v4 tested with real contracts |
| | Qorvex UniswapX filler + Hooks Routing Rebate enrolment | ❌ not built (see §5) |
| **3 · Execution & risk** | Netting, tranches, verified senior (Coinbase), hedged (Panoptic), impact-aware caps | Impact-aware cap ✅ (pulled forward); the rest deferred per roadmap; `minFeeOutBps` and `shareClass` are reserved and rejected until they ship |
| **4 · Network** | Brevis record import / ZK backtests, open passport standard, Zodiac Roles compiler, CollateralOracle | Deferred per roadmap |

## 2. Verification

**Contracts — `forge test`: 100 tests, 13 suites, all passing.** Integrations are exercised with the real code,
not mocks: Uniswap v4 PoolManager/PositionManager, Permit2, EAS + SchemaRegistry, Chainlink llo-feeds v0.3.0
`Verifier` + `VerifierProxy` (reports signed in the exact on-chain format by a local f=1 oracle set), Morpho
Vault V2 + factory, Uniswap v3 factory + NonfungiblePositionManager (published npm artifacts), and the Reactive
library (ReactVM mode). The invariant suite runs random deposits, exits, trades, rebalances, time and checkpoints
and asserts PRD §6 invariants: solvency (idle + reserved always backed), high-water mark never decreases, only the
vault's position holds liquidity in its pool, escrowed shares == bond + pending exits.

| PRD invariant (§6) | Where enforced | Test evidence |
|---|---|---|
| 1 Only Qorvex vaults change liquidity | `QorvexHook.beforeAdd/RemoveLiquidity` | `test_hook_blocksNonVaultLiquidity`, `invariant_onlyVaultLiquidity` |
| 2 Every rebalance satisfies the mandate | `_executeIntent` pre/post checks | 9 `test_intent_mandate*` tests |
| 3 Nonce executes at most once | `IntentVerifier.consume` | `test_intent_replayFails` |
| 4 Rounding favours the vault | `_quoteDeposit` (shares ↓, amounts ↑), `_cbRedeem` (payouts ↓) | `test_deposit_proRataAndBasket`, `invariant_solvency` |
| 5 Bonded liquidity locked while claims pending | vault `withdrawBond`, junior batches, hook `ExitParity` | `test_exitParity_*` (3) |
| 6 Fees only above HWM; HWM never decreases | `_settleFees` | `test_checkpoint_*`, `invariant_hwmMonotonic`, fuzz |
| 7 Only the depositor sends their assets out | no other transfer path; sentinel → idle only | sentinel tests |
| 8 Withdrawals never depend on the oracle | exits use oracle-free `spotTwap` | `test_withdraw_neverReadsOracle`, `..._oracleOutage...` |
| 9 Risk-increasing changes only after timelock | `QorvexRegistry` | registry tests |

**SDK — `vitest`: 13 tests** (TickMath port, movedBps/swapToRatio/fee math parity with Solidity, mandate risk
classification parity, pre-flight, backtest, report encoding).

**Live stack — `services/test/e2e.ts`: 17/17 checks** against anvil + DeployLocal + services: curator bot
pre-flights, signs and relays an intent; keeper submits; Permit2 deposit; trading fees raise E above 1; epoch
checkpoint writes an EAS attestation issued by PassportAttester; indexer, portfolio and passport APIs agree;
instant withdrawal; v3 position migrated in one tx; Morpho allocate/deallocate; risk-increasing mandate change
queued and vetoed; sentinel derisk; full exit afterwards; alerts raised.

**App** — every page loads with no console errors (Playwright); in-browser flows verified: Permit2 approvals +
EIP-712 permit + `depositWithPermit2`, withdrawal, curator EIP-712 intent signing and relay posting.

**Gas (forge gas report, local):** deposit ≈ 171k, zapDeposit ≈ 357k, requestWithdraw (instant) ≈ 190k,
processQueue ≈ 416k, claim ≈ 119k, executeIntent ≈ 500–600k (remove + venue swap + add + mandate checks),
checkpoint ≈ 0.9–1.06M (fee settlement + EAS attestation + capacity). Traders pay one extra `extsload` per swap and
an oracle write at most once per 60 s (`beforeSwap`); `afterSwap` is off.

## 3. Decisions where the PRD left details open

Each choice is the narrowest reading consistent with the PRD; none changes its stated behaviour.

1. **Swap venue for rebalances and zaps.** A single-vault pool has no other liquidity to swap against once the
   vault removes its own. Rebalances therefore swap inside the same PoolManager unlock on a governance-allowed
   vanilla v4 pool of the same pair (`ProtocolConfig.setSwapVenue`, default: the Qorvex pool), with the output
   checked against the reference price within `maxSlippageBps` and the size capped by `maxSwapBpsOfDepth`.
2. **"Liquidity moved".** Share of the old position's liquidity pulled out of its ticks:
   `L_old·(W_old − overlap) + max(0, L_old − L_new)·overlap` over `L_old·W_old`. First deployment moves 0.
3. **"Depth".** In-range virtual reserves of the swap venue (`L/√P`, `L·√P`); the impact-aware cap uses the same.
4. **Reference price.** TWAP tick while it agrees with the verified Chainlink price (PRD open question); for a pool
   younger than its TWAP window, spot must match the oracle and the oracle is the reference (warm-up).
5. **Deposits are pro-rata** in the vault's own token mix (Gamma-style mixed-ratio pricing avoided); the HODL basket
   is equalised as in Hurdl so a deposit never changes E. Single-token zaps benchmark against the mix actually
   deposited (benchmarking a one-sided deposit against one token would pay curators for beta); two-token zaps and
   migrations benchmark against the tokens supplied ("the HODL basket starts from the tokens actually migrated").
6. **Exit queue.** Withdrawals are instant when idle covers them (no position) or the pool is within the protocol
   exit band of its TWAP (oracle-free); otherwise shares are escrowed and processed in batches — depositors first,
   then curator capital — by anyone (`processQueue`), then claimed by anyone to the requester's receiver.
7. **Curator bond** is vault shares held in escrow (junior), seeded at creation; capacity is also bounded by
   `bondValue / minBondBps`. Slashing burns bond shares (value accrues to depositors) only for an on-chain drawdown
   breach or a sentinel-confirmed violation.
8. **Intent rejection metric.** Reverted transactions leave no trace, so `reportRejectedIntent` re-runs an intent
   in isolation; if it fails a mandate rule the nonce is burned and the epoch's rejection count (attested in the
   passport) increments. Price/signature/window failures are not counted.
9. **Passport tiers.** Default tiers New / Proven (30 epochs, avg alpha ≥ 0, drawdown ≤ 10 %) / Established
   (90 epochs, drawdown ≤ 15 %); caps in 18-decimal quote (USD) units, which assumes token1 is the USD quote (true
   for the ETH/USDC launch pair). Aggregation across a curator's vaults: TVL-weighted mean epoch alpha, worst current
   drawdown.
10. **Upgradeability.** Hook immutable; vault logic behind an `UpgradeableBeacon` owned by governance (PRD open
    question's current proposal). The vault is split into core + two delegatecall modules to fit EIP-170.
11. **Fee changes** settle at the old rate first; a fee *increase* cannot execute without a successful settlement
    (so it cannot be timed to an oracle outage).
12. **Mandate risk classification.** Ambiguous-direction fields (TWAP window, epoch length) are always timelocked.

## 4. Threat model coverage (PRD §11)

| Threat | Mitigation in code |
|---|---|
| Share/withdrawal accounting bug | minimal hook; rounding in the vault's favour; internal idle tracking; invariant + fuzz suites |
| Price manipulation | PriceGuard three-way consensus on deposits, rebalances, fee settlement; swap output floor vs reference price |
| Donations | `beforeDonate` reverts; direct transfers ignored (`test_deposit_donationsDoNotMoveSharePrice`) |
| Stolen curator key | signer can only act inside the mandate; sentinel freeze; key rotation timelocked; ERC-1271 keys supported |
| Malicious curator within mandate | cost cap, per-rebalance and per-epoch move limits, capacity tiers, bond slashing |
| Hostile pool / hook impersonation | only the factory initialises pools; hook checks pool + vault registration on every path; `isVault` |
| Intent replay/tampering | EIP-712 domain (chain + verifier), per-vault nonces, validity window |
| Liveness failure | every trigger is a public function; exits need no keeper |
| Morpho mispricing | reference-price valuation with haircut (doubled without consensus); caps and timelocks stay with Morpho |
| JIT/flash gaming of checkpoints | deposits/withdrawals priced pro-rata at the reference price; no keeper-only path |

## 5. Outstanding limitations and blocked items

**Blocked by credentials / network access in the build environment**
- **Chainlink Data Streams live API**: requires Data Streams API credentials. `DataStreamsApiClient` implements the
  documented REST + HMAC scheme but was not exercised against the live endpoint. On-chain verification uses
  Chainlink's real `Verifier`/`VerifierProxy` code (locally with a local oracle set).
- **Base mainnet / Base Sepolia**: no RPC access from the build environment, so no fork tests or live deployment.
  `DeployBase.s.sol` takes every external address from env (PoolManager, VerifierProxy, feed id, Reactive callback
  proxy); verify each against official docs before deploying. The ETH/USD feed id used locally is a placeholder
  constant for the local verifier.
- **Reactive Network**: contracts are implemented and tested in ReactVM mode (react → callback payload → vault),
  but not deployed to Reactive (needs REACT funding and the Base callback-proxy address).
- Documentation sites (Morpho, Chainlink, Coinbase, Trail of Bits, Uniswap routing) were unreachable; interfaces
  were taken from the protocols' source repositories instead (vault-v2, chainlink-evm llo-feeds, eas-contracts,
  reactive-lib, v4-core/periphery).

**Not built (scope)**
- **Qorvex UniswapX filler and Hooks Routing Rebate (Brevis) enrolment** (release 2): require UniswapX filler
  infrastructure/allowlisting and program enrolment off-chain; no contract changes are needed for vault liquidity
  to be routable (static-fee hook, no return deltas).
- **Release 3/4 modules** (netting, tranches, verified senior via Coinbase Verifications, Panoptic hedged class,
  Brevis proofs, Zodiac Roles compiler, CollateralOracle): deferred exactly as the roadmap gates them.
- **Submitter tip**: the PRD economics table mentions an optional tip "set in the intent", but the PRD's
  `RebalanceIntent` struct has no tip field; the struct was kept exactly as specified, so tips are not implemented.
- **Aerodrome Slipstream**: supported through the shared NonfungiblePositionManager ABI but only tested with
  Uniswap v3's manager; staked positions must be withdrawn from the gauge by the owner first (pays out AERO).
- **Native-ETH v4 positions** are rejected by the migration router (ERC-20 pairs only).

**Known trade-offs**
- Curator fee shares are ordinary transferable shares; only the bond is junior-locked. A curator could move earned
  fee shares to another address and exit as a depositor; the bond (≥ min bond % of TVL) always stays junior.
- Exits are queued while the pool price is away from its TWAP; an attacker would have to hold a manipulated price
  against arbitrage to delay them, but cannot block them permanently or take funds.
- Checkpoints cost ~1M gas (EAS attestation included); acceptable on Base, worth optimising.
- Backtests in the console use the pool's swap history when it exists and a clearly labelled synthetic series
  otherwise; fee income depends on the user-supplied volume/liquidity-share assumptions.
- `node:sqlite` is experimental in Node 22 (prints a warning); swap for Postgres in production.
- **Not audited.** Launch must follow PRD §13: audits, capped deposits, small curator cohort.
