import type { Mandate, RebalanceIntent, VaultState } from './types.js';
import { BPS, getSqrtPriceAtTick, liquidityForAmounts, movedBps, swapToRatio, virtualReserves, token0InToken1, value } from './math.js';

const hours = (s: number) => (s % 3600 === 0 ? `${s / 3600} hour${s === 3600 ? '' : 's'}` : `${Math.round(s / 60)} minutes`);
const pct = (bps: number, digits = 2) => `${(bps / 100).toFixed(digits).replace(/\.?0+$/, '')}%`;
/** ticks of total width -> ± percentage around the centre */
const widthPct = (ticks: number) => `±${(((1.0001 ** (ticks / 2)) - 1) * 100).toFixed(2).replace(/\.?0+$/, '')}%`;

/** The mandate in plain language, as the depositor app shows it (PRD §8.1 "Evaluate"). */
export function describeMandate(m: Mandate): string[] {
  const perDay = (86400 / m.epochLength) * m.maxRebalancesPerEpoch;
  return [
    `Rebalances at most ${m.maxRebalancesPerEpoch} times per ${hours(m.epochLength)} epoch (≈${perDay.toFixed(perDay % 1 ? 1 : 0)} a day), and never within ${hours(m.minRebalanceInterval)} of the last one.`,
    `Range never narrower than ${widthPct(m.minWidthTicks)} nor wider than ${widthPct(m.maxWidthTicks)}; the reference price must sit in the middle ${pct(m.maxCenterOffsetBps)} of the range.`,
    `Never moves more than ${pct(m.maxMoveBps)} of liquidity at once, ${pct(m.maxMovePerEpochBps)} per epoch.`,
    `Rebalance swaps are capped at ${pct(m.maxSwapBpsOfDepth)} of pool depth.`,
    `Every action needs spot, the ${hours(m.twapWindow)} TWAP and Chainlink to agree within ${pct(m.priceToleranceBps)}.`,
    `A rebalance may not cost more than the fees earned since the last one plus ${pct(m.costAllowanceBps)} of the vault.`,
    `Performance fee: ${pct(m.performanceFeeBps)} of alpha over HODL, only above the high-water mark. No management fee.`,
    `Curator bond of at least ${pct(m.minBondBps)} of TVL is junior to depositors; drawdown beyond ${pct(m.maxDrawdownBps)} allows slashing.`,
    `If the curator is silent for ${m.deadmanEpochs} epochs, anyone can move liquidity to the ${widthPct(m.safeWidthTicks)} safe range.`,
    `Risk-increasing changes wait ${hours(m.timelock)}; withdrawals stay open the whole time.`,
  ];
}

export interface MandateDiffEntry {
  field: keyof Mandate;
  from: string;
  to: string;
  reducesRisk: boolean;
}

const LOWER_IS_SAFER: (keyof Mandate)[] = [
  'maxWidthTicks', 'maxCenterOffsetBps', 'maxRebalancesPerEpoch', 'maxMoveBps', 'maxMovePerEpochBps', 'maxSwapBpsOfDepth',
  'priceToleranceBps', 'costAllowanceBps', 'maxTvl', 'impactThresholdBps', 'deadmanEpochs', 'maxDrawdownBps', 'performanceFeeBps',
];
const HIGHER_IS_SAFER: (keyof Mandate)[] = ['minWidthTicks', 'minRebalanceInterval', 'typicalSwapBps', 'safeWidthTicks', 'minBondBps', 'timelock'];
const MUST_EQUAL: (keyof Mandate)[] = ['twapWindow', 'epochLength'];

/** Which proposed changes apply at once and which wait for the timelock (mirrors MandateLib.isRiskReducing). */
export function diffMandate(prev: Mandate, next: Mandate): { entries: MandateDiffEntry[]; immediate: boolean } {
  const entries: MandateDiffEntry[] = [];
  for (const k of Object.keys(prev) as (keyof Mandate)[]) {
    const a = prev[k];
    const b = next[k];
    if (a === b) continue;
    let reduces = false;
    if (LOWER_IS_SAFER.includes(k)) reduces = BigInt(b) <= BigInt(a);
    else if (HIGHER_IS_SAFER.includes(k)) reduces = BigInt(b) >= BigInt(a);
    else if (MUST_EQUAL.includes(k)) reduces = false;
    entries.push({ field: k, from: String(a), to: String(b), reducesRisk: reduces });
  }
  return { entries, immediate: entries.every((e) => e.reducesRisk) };
}

export interface PreflightCheck {
  rule: string;
  pass: boolean;
  detail: string;
}

export interface PreflightResult {
  ok: boolean;
  checks: PreflightCheck[];
  estimate: {
    movedBps: bigint;
    swapZeroForOne: boolean;
    swapAmountIn: bigint;
    swapCapped: boolean;
    estCost: bigint; // token1 units: venue fee on the swap
    newLiquidity: bigint;
    costCap: bigint;
  };
}

/**
 * Pre-flight an intent against the mandate before signing (PRD §8.2 "Operate"): pass/fail per rule plus the
 * estimated cost. The on-chain vault re-checks everything; this only saves curators a rejected intent.
 * @param venue in-range liquidity and sqrt price of the swap venue, and its fee in pips (500 = 0.05%).
 * @param feesSinceValue fees earned since the last rebalance, token1 units at the reference price.
 */
export function preflightIntent(
  intent: RebalanceIntent,
  v: VaultState,
  now: number,
  venue: { liquidity: bigint; sqrtPriceX96: bigint; fee: number },
  feesSinceValue: bigint = 0n,
): PreflightResult {
  const m = v.mandate;
  const checks: PreflightCheck[] = [];
  const add = (rule: string, pass: boolean, detail: string) => checks.push({ rule, pass, detail });
  const spacing = v.poolKey.tickSpacing;
  const width = intent.tickUpper - intent.tickLower;

  add('Signature window', now >= Number(intent.validAfter) && now <= Number(intent.validUntil), `valid ${intent.validAfter}–${intent.validUntil}`);
  add('Curator not frozen', now >= Number(v.frozenUntil), v.frozenUntil > 0n ? `frozen until ${v.frozenUntil}` : 'not frozen');
  add('Price consensus', v.consensus.ok, v.consensus.ok ? 'spot, TWAP and Chainlink agree' : `reason ${v.consensus.reason}`);
  add('Tick alignment', intent.tickLower % spacing === 0 && intent.tickUpper % spacing === 0 && width > 0, `spacing ${spacing}`);
  add('Range width', width >= m.minWidthTicks && width <= m.maxWidthTicks, `${width} ticks (allowed ${m.minWidthTicks}–${m.maxWidthTicks})`);
  const ref = v.consensus.ok ? v.consensus.refTick : v.spotTick;
  const inside = ref >= intent.tickLower && ref < intent.tickUpper;
  const offsetBps = width > 0 ? Math.round((Math.abs(2 * ref - (intent.tickLower + intent.tickUpper)) * 10_000) / width) : 10_000;
  add('Reference price near centre', inside && offsetBps <= m.maxCenterOffsetBps, `offset ${offsetBps} bps of half-width (max ${m.maxCenterOffsetBps})`);
  const next = Number(v.lastRebalanceAt) + m.minRebalanceInterval;
  add('Rebalance interval', v.lastRebalanceAt === 0n || now >= next, v.lastRebalanceAt === 0n ? 'first rebalance' : `next allowed at ${next}`);
  add('Rebalances this epoch', v.rebalancesThisEpoch < m.maxRebalancesPerEpoch, `${v.rebalancesThisEpoch}/${m.maxRebalancesPerEpoch}`);
  add('Slippage within tolerance', intent.maxSlippageBps <= m.priceToleranceBps, `${intent.maxSlippageBps} ≤ ${m.priceToleranceBps} bps`);
  add('No netting floor (release 3)', intent.minFeeOutBps === 0, `minFeeOutBps ${intent.minFeeOutBps}`);

  // Simulate the re-ratio and new liquidity at the reference price.
  const sqrtRef = v.consensus.ok ? v.consensus.refSqrtPriceX96 : v.sqrtPriceX96;
  const sqrtA = getSqrtPriceAtTick(intent.tickLower);
  const sqrtB = getSqrtPriceAtTick(intent.tickUpper);
  const [pos0, pos1] = (() => {
    if (v.liquidity === 0n) return [0n, 0n];
    const a = getSqrtPriceAtTick(v.tickLower);
    const b = getSqrtPriceAtTick(v.tickUpper);
    return amountsLocal(sqrtRef, a, b, v.liquidity);
  })();
  const total0 = v.idle0 + pos0;
  const total1 = v.idle1 + pos1;
  const sw = swapToRatio(total0, total1, sqrtRef, sqrtA, sqrtB);
  const [rx, ry] = virtualReserves(venue.liquidity, venue.sqrtPriceX96);
  const cap = ((sw.zeroForOne ? rx : ry) * BigInt(m.maxSwapBpsOfDepth)) / BPS;
  const amountIn = sw.amountIn > cap ? cap : sw.amountIn;
  const feeIn = (amountIn * BigInt(venue.fee)) / 1_000_000n;
  const estCost = sw.zeroForOne ? token0InToken1(feeIn, sqrtRef) : feeIn;
  let n0 = total0;
  let n1 = total1;
  if (sw.zeroForOne) {
    n0 -= amountIn;
    n1 += token0InToken1(amountIn - feeIn, sqrtRef);
  } else {
    n1 -= amountIn;
    n0 += ((amountIn - feeIn) << 192n) / (sqrtRef * sqrtRef);
  }
  const newL = liquidityForAmounts(sqrtRef, sqrtA, sqrtB, n0, n1);
  const moved = movedBps(v.tickLower, v.tickUpper, v.liquidity, intent.tickLower, intent.tickUpper, newL);
  add('Liquidity moved', moved <= BigInt(m.maxMoveBps), `${moved} bps (max ${m.maxMoveBps})`);
  add('Epoch move budget', BigInt(v.movedBpsThisEpoch) + moved <= BigInt(m.maxMovePerEpochBps), `${BigInt(v.movedBpsThisEpoch) + moved} of ${m.maxMovePerEpochBps} bps`);
  const vaultValue = value(total0, total1, sqrtRef);
  const costCap = feesSinceValue + (vaultValue * BigInt(m.costAllowanceBps)) / BPS;
  add('Cost cap', estCost <= costCap, `est. ${estCost} ≤ cap ${costCap} (token1 units)`);

  return {
    ok: checks.every((c) => c.pass),
    checks,
    estimate: { movedBps: moved, swapZeroForOne: sw.zeroForOne, swapAmountIn: amountIn, swapCapped: amountIn < sw.amountIn, estCost, newLiquidity: newL, costCap },
  };
}

function amountsLocal(sqrtP: bigint, a: bigint, b: bigint, l: bigint): [bigint, bigint] {
  // local copy to avoid a cycle; identical to math.amountsForLiquidity
  const Q = 1n << 96n;
  const a0 = (lo: bigint, hi: bigint) => ((l << 96n) * (hi - lo)) / hi / lo;
  const a1 = (lo: bigint, hi: bigint) => (l * (hi - lo)) / Q;
  if (sqrtP <= a) return [a0(a, b), 0n];
  if (sqrtP < b) return [a0(sqrtP, b), a1(a, sqrtP)];
  return [0n, a1(a, b)];
}

/** PRD §12 defaults for an ETH/USDC-type vault (mirrors script/lib/QorvexDefaults.sol). */
export function defaultEthUsdcMandate(tickSpacing: number, maxTvl: bigint): Mandate {
  const al = (t: number) => Math.floor(t / tickSpacing) * tickSpacing;
  return {
    minWidthTicks: al(400),
    maxWidthTicks: al(4000),
    maxCenterOffsetBps: 5000,
    minRebalanceInterval: 3600,
    maxRebalancesPerEpoch: 6,
    maxMoveBps: 5000,
    maxMovePerEpochBps: 20000,
    maxSwapBpsOfDepth: 50,
    priceToleranceBps: 50,
    twapWindow: 1800,
    costAllowanceBps: 5,
    maxTvl,
    impactThresholdBps: 25,
    typicalSwapBps: 1000,
    safeWidthTicks: al(2000),
    deadmanEpochs: 3,
    maxDrawdownBps: 1000,
    minBondBps: 300,
    performanceFeeBps: 1000,
    epochLength: 86400,
    timelock: 172800,
  };
}

export const MANDATE_COMPONENTS = [
  { name: 'minWidthTicks', type: 'uint24' },
  { name: 'maxWidthTicks', type: 'uint24' },
  { name: 'maxCenterOffsetBps', type: 'uint16' },
  { name: 'minRebalanceInterval', type: 'uint32' },
  { name: 'maxRebalancesPerEpoch', type: 'uint16' },
  { name: 'maxMoveBps', type: 'uint16' },
  { name: 'maxMovePerEpochBps', type: 'uint32' },
  { name: 'maxSwapBpsOfDepth', type: 'uint16' },
  { name: 'priceToleranceBps', type: 'uint16' },
  { name: 'twapWindow', type: 'uint32' },
  { name: 'costAllowanceBps', type: 'uint16' },
  { name: 'maxTvl', type: 'uint128' },
  { name: 'impactThresholdBps', type: 'uint16' },
  { name: 'typicalSwapBps', type: 'uint16' },
  { name: 'safeWidthTicks', type: 'uint24' },
  { name: 'deadmanEpochs', type: 'uint8' },
  { name: 'maxDrawdownBps', type: 'uint16' },
  { name: 'minBondBps', type: 'uint16' },
  { name: 'performanceFeeBps', type: 'uint16' },
  { name: 'epochLength', type: 'uint32' },
  { name: 'timelock', type: 'uint32' },
] as const;
