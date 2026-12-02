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
| | Liquidity-manager migration: Gamma Hypervisor and Arrakis V2 shares (`migrateLpVault`) | ✅ tested against the real Gamma and Arrakis V2 contracts (pinned sources) |
| | Qorvex UniswapX filler (`QorvexFiller`: netting against rebalances, routing through the Qorvex pool) | ✅ tested against UniswapX's `ExclusiveDutchOrderReactor` + Permit2; filler service + order book |
| | Hooks Routing Rebate enrolment | ⛔ off-chain program enrolment (§5); the hook is routable as is |
| | Submitter tip (curator-signed `TipAuthorization`, tip escrow) | ✅ |
| **3 · Execution & risk** | Netting (`minFeeOutBps` rebate floor, filler allowlist) | ✅ |
| | Senior/junior tranches (`TrancheManager`) | ✅ |
| | Verified senior class (Coinbase Verifications `AttestationIndexer` on the OP EAS predeploy) | ✅ tested against Coinbase's indexer |
| | Hedged class (`HedgeModule`: Panoptic short ITM calls) | ✅ tested against real Panoptic v1 |
| | Depositor voting on mandate changes (`MandateVoting`) | ✅ |
| | Impact-aware caps | ✅ |
| **4 · Network** | Brevis track-record import (`TrackRecordImporter` + circuit) and private ZK backtests (`BacktestVerifier` + circuit) | ✅ circuits constraint-tested; local bridge stands in for Brevis' gateway (§5) |
| | Open passport standard (governance-approved writers, imported records) | ✅ |
| | Zodiac Roles compiler (SDK) + `MandateRolesCondition` | ✅ applied to real Roles v2.1.1 on a real Safe |
| | CollateralOracle (shares as Morpho Blue collateral) | ✅ tested on a real Morpho Blue market |

## 2. Verification

**Contracts — `forge test`: 153 tests, 23 suites, all passing.** Integrations are exercised with the real code,
not mocks: Uniswap v4 PoolManager/PositionManager, Permit2, EAS + SchemaRegistry, Chainlink llo-feeds v0.3.0
`Verifier` + `VerifierProxy` (reports signed in the exact on-chain format by a local f=1 oracle set), Morpho
Vault V2 + factory, Uniswap v3 factory + NonfungiblePositionManager + SwapRouter02 (published npm artifacts), the
Reactive library (ReactVM mode), and for releases 3/4 UniswapX's ExclusiveDutchOrderReactor, Morpho Blue, Coinbase's
AttestationIndexer, Panoptic v1, Gamma's Hypervisor, Arrakis V2, Brevis' app framework, and Zodiac Roles v2.1.1 on
Safe 1.3.0. The invariant suite runs random deposits, exits, trades, rebalances, time and checkpoints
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

**SDK — `vitest`: 21 tests** (TickMath port, movedBps/swapToRatio/fee math parity with Solidity, mandate risk
classification parity, pre-flight, backtest, report encoding, and the Zodiac compiler: output identical to the
fixture applied on-chain, Roles call decoding, allowances, coverage of every mandate field).

**Circuits — `go test ./...`:** both Brevis app circuits are solved with gnark's test engine against their exact
off-chain mirrors (outputs byte-identical, keccak commitments included) and reject inflated outputs, another
curator's or pool's data, cherry-picked epochs and strategies outside the mandate.

**Live stack — `services/test/e2e.ts`: 34/34 checks** against anvil + DeployLocal + DeployLocalExtras + services:
curator bot pre-flights, signs and relays an intent; keeper submits; Permit2 deposit; trading fees raise E above 1;
epoch checkpoint writes an EAS attestation issued by PassportAttester; indexer, portfolio and passport APIs agree;
instant withdrawal; v3 position migrated in one tx; Morpho Vault V2 allocate/deallocate; senior and junior tranche
deposits; the verified senior class refuses an unverified wallet, then accepts it after a Coinbase "Verified
Account" attestation is indexed; hedged-class deposit and redemption; USDC borrowed on Morpho Blue against vault
shares; Gamma and Arrakis V2 shares migrated; a swapper's UniswapX order filled by the Qorvex filler; the compiled
Zodiac policy applied through the curator Safe (in-mandate call allowed, outsider approval denied); Brevis track
record imported (12 epochs credited) and a private backtest verified on-chain; depositors block a risk-increasing
change by vote; a curator-signed tip paid to the submitter; mandate change vetoed; sentinel derisk; full exit;
alerts raised.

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
13. **Submitter tip.** The PRD's `RebalanceIntent` struct has no tip field and was kept as specified; the tip is a
    separate curator-key signature over `(intentDigest, tipShares)` paid from a curator-funded escrow of vault
    shares (`fundTips`), so the intent and its signature are unchanged.
14. **Depositor voting.** Objections are expressed by locking vault shares while a risk-increasing change waits out
    its timelock; 20 % of depositor-owned supply (excluding bond, tip escrow and the curator's shares) blocks it.
    Locked shares keep their exposure and unlock instantly, so voting never delays an exit. Curator-key changes are
    not votable (the sentinel can veto them).
15. **Netting.** A vault's rebalance swap is crossed against UniswapX orders only through an allowlisted filler, and
    only at or above the reference price plus the intent's `minFeeOutBps` rebate; otherwise the venue swap runs.
16. **Share classes** are modules holding Standard shares: tranches redistribute the pools' alpha at each epoch roll
    (junior earns a share of senior alpha and covers senior losses up to a cap); the verified class token can only
    be held by Coinbase-verified wallets (exits are never gated); the hedged class shorts deep ITM calls on Panoptic
    sized so the short offsets the class's token0 exposure including Panoptic's ITM credit
    (size = exposure / (1 − intrinsic fraction)), margined in both collateral trackers. If the hedge cannot be closed
    at exit, the holder's margin is recorded as a claim instead of blocking the exit.
17. **CollateralOracle** prices a share at the guarded reference price minus a haircut (doubled when prices disagree),
    in Morpho Blue's `price()` scale; it never reads a manipulable spot price alone.
18. **Open passport standard.** Governance-approved writers attest epochs for their own (non-Qorvex) vaults into the
    same schema and passport aggregation; Brevis-proven imports are credited separately and capped (90 epochs).
19. **Track-record import source.** The circuit proves `EpochAttested` events of a passport deployment (another chain
    or an earlier deployment). Brevis receipts carry at most four log fields, so the vault topic is not proven;
    consecutive epoch numbers and strictly increasing blocks prevent cherry-picking inside the window.
20. **Private backtests** replay a range strategy in sqrt-price space over a pool's proven v4 `Swap` events with fee
    capture from the swap's `amount1` and pool liquidity; the strategy (width, trigger, salt) is committed by keccak
    and proven to lie inside the mandate's width bounds and rebalance budget.
21. **Zodiac.** Rules Roles can express natively (pair, fee tiers, recipients, approvals, call budgets) use Roles
    operators/allowances; relative rules (range width and centring vs the pool's TWAP, liquidity moved, swap size vs
    depth, slippage vs TWAP) use the `MandateRolesCondition` custom condition. Vault-only rules are reported as such.
22. **Third-party sources with incompatible compilers** (Panoptic, Gamma, Arrakis, Roles/Safe) are compiled with their
    own settings into committed fixtures (`scripts/build-external-fixtures.sh`) and deployed by bytecode.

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

**Not built / external programs**
- **Hooks Routing Rebate enrolment**: an off-chain program; the hook is routable as is (static fee, no return deltas)
  and the UniswapX filler routes order flow through the Qorvex pool.
- **Brevis gateway proving**: Brevis' hosted gateway (receipt proofs + aggregation) is not reachable from the build
  environment (proxy 403). The app circuits are constraint-tested with gnark and the local bridge plays
  BrevisRequest (checks the circuit's constraints on the real logs, then calls `brevisCallback`). On Base the vk
  hashes come from compiling the circuits (`sdk.Compile`) and BrevisRequest verifies the proof on-chain.
- **Coinbase Verifications** locally uses a dev account as the attester against Coinbase's real `AttestationIndexer`
  and the EAS code placed at the OP-stack predeploy; on Base the attestation comes from Coinbase.
- **Arrakis Modular** (the PRD's "Arrakis Uniswap V4 module") needs an Arrakis partnership, as the PRD says; migration
  *from* Arrakis V2 vaults (deprecated but still holding liquidity) is supported.
- **Aerodrome Slipstream**: supported through the shared NonfungiblePositionManager ABI but only tested with
  Uniswap v3's manager; staked positions must be withdrawn from the gauge by the owner first (pays out AERO).
- **Native-ETH v4 positions** are rejected by the migration router (ERC-20 pairs only).
- **Local stand-ins**: the SingletonFactory (EIP-2470, used by Roles v2.1), the EAS predeploy and linked libraries are
  placed at their fixed addresses with `anvil_setCode`; the second ("legacy") passport deployment with a seeded
  history stands in for Qorvex on another chain.

**Known trade-offs**
- Curator fee shares are ordinary transferable shares; only the bond is junior-locked. A curator could move earned
  fee shares to another address and exit as a depositor; the bond (≥ min bond % of TVL) always stays junior.
- Exits are queued while the pool price is away from its TWAP; an attacker would have to hold a manipulated price
  against arbitrage to delay them, but cannot block them permanently or take funds.
- Checkpoints cost ~1M gas (EAS attestation included); acceptable on Base, worth optimising.
- Backtests in the console use the pool's swap history when it exists and a clearly labelled synthetic series
  otherwise; fee income depends on the user-supplied volume/liquidity-share assumptions.
- `node:sqlite` is experimental in Node 22 (prints a warning); swap for Postgres in production.
- Panoptic's oracle needs the v3 pool's observation ring; on a fresh local chain the hedged class stays unhedged
  (reported as such) until the market simulator has written enough observations.
- The Brevis track-record circuit cannot bind the vault topic (4-field limit, decision 19).
- **Not audited.** Launch must follow PRD §13: audits, capped deposits, small curator cohort.
