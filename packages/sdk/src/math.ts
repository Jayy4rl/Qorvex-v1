/**
 * Fixed-point math mirrored from the contracts (Valuation, RebalanceMath, CapacityLib, AlphaLedger) so the
 * apps, the preflight checker and the backtester compute exactly what the chain will.
 */
export const Q96 = 1n << 96n;
export const ONE = 10n ** 18n;
export const BPS = 10_000n;
export const MIN_TICK = -887272;
export const MAX_TICK = 887272;

export function mulDiv(a: bigint, b: bigint, d: bigint): bigint {
  return (a * b) / d;
}

export function mulDivUp(a: bigint, b: bigint, d: bigint): bigint {
  const p = a * b;
  return p / d + (p % d === 0n ? 0n : 1n);
}

/** Uniswap TickMath.getSqrtPriceAtTick, exact port. */
export function getSqrtPriceAtTick(tick: number): bigint {
  const absTick = BigInt(Math.abs(tick));
  if (absTick > BigInt(MAX_TICK)) throw new Error('tick out of range');
  let ratio =
    (absTick & 0x1n) !== 0n ? 0xfffcb933bd6fad37aa2d162d1a594001n : 0x100000000000000000000000000000000n;
  const m: [bigint, bigint][] = [
    [0x2n, 0xfff97272373d413259a46990580e213an],
    [0x4n, 0xfff2e50f5f656932ef12357cf3c7fdccn],
    [0x8n, 0xffe5caca7e10e4e61c3624eaa0941cd0n],
    [0x10n, 0xffcb9843d60f6159c9db58835c926644n],
    [0x20n, 0xff973b41fa98c081472e6896dfb254c0n],
    [0x40n, 0xff2ea16466c96a3843ec78b326b52861n],
    [0x80n, 0xfe5dee046a99a2a811c461f1969c3053n],
    [0x100n, 0xfcbe86c7900a88aedcffc83b479aa3a4n],
    [0x200n, 0xf987a7253ac413176f2b074cf7815e54n],
    [0x400n, 0xf3392b0822b70005940c7a398e4b70f3n],
    [0x800n, 0xe7159475a2c29b7443b29c7fa6e889d9n],
    [0x1000n, 0xd097f3bdfd2022b8845ad8f792aa5825n],
    [0x2000n, 0xa9f746462d870fdf8a65dc1f90e061e5n],
    [0x4000n, 0x70d869a156d2a1b890bb3df62baf32f7n],
    [0x8000n, 0x31be135f97d08fd981231505542fcfa6n],
    [0x10000n, 0x9aa508b5b7a84e1c677de54f3e99bc9n],
    [0x20000n, 0x5d6af8dedb81196699c329225ee604n],
    [0x40000n, 0x2216e584f5fa1ea926041bedfe98n],
    [0x80000n, 0x48a170391f7dc42444e8fa2n],
  ];
  for (const [bit, mult] of m) if ((absTick & bit) !== 0n) ratio = (ratio * mult) >> 128n;
  if (tick > 0) ratio = ((1n << 256n) - 1n) / ratio;
  return (ratio >> 32n) + (ratio % (1n << 32n) === 0n ? 0n : 1n);
}

/** Approximate inverse (float) — fine for UI and backtests; on-chain math always uses exact ticks. */
export function tickAtSqrtPrice(sqrtPriceX96: bigint): number {
  const p = Number(sqrtPriceX96) / 2 ** 96;
  return Math.floor(Math.log(p * p) / Math.log(1.0001));
}

export function priceFromTick(tick: number, decimals0: number, decimals1: number): number {
  return 1.0001 ** tick * 10 ** (decimals0 - decimals1);
}

export function tickFromPrice(price: number, decimals0: number, decimals1: number): number {
  return Math.floor(Math.log(price / 10 ** (decimals0 - decimals1)) / Math.log(1.0001));
}

export function alignTick(tick: number, spacing: number): number {
  return Math.floor(tick / spacing) * spacing;
}

export function token0InToken1(amount0: bigint, sqrtP: bigint): bigint {
  return mulDiv(mulDiv(amount0, sqrtP, Q96), sqrtP, Q96);
}

export function token1InToken0(amount1: bigint, sqrtP: bigint): bigint {
  return mulDiv(mulDiv(amount1, Q96, sqrtP), Q96, sqrtP);
}

export function value(amount0: bigint, amount1: bigint, sqrtP: bigint): bigint {
  return token0InToken1(amount0, sqrtP) + amount1;
}

export function amountsForLiquidity(sqrtP: bigint, sqrtA: bigint, sqrtB: bigint, liquidity: bigint): [bigint, bigint] {
  if (liquidity === 0n) return [0n, 0n];
  if (sqrtA > sqrtB) [sqrtA, sqrtB] = [sqrtB, sqrtA];
  const a0 = (lo: bigint, hi: bigint) => mulDiv(mulDiv(liquidity << 96n, hi - lo, hi), 1n, lo);
  const a1 = (lo: bigint, hi: bigint) => mulDiv(liquidity, hi - lo, Q96);
  if (sqrtP <= sqrtA) return [a0(sqrtA, sqrtB), 0n];
  if (sqrtP < sqrtB) return [a0(sqrtP, sqrtB), a1(sqrtA, sqrtP)];
  return [0n, a1(sqrtA, sqrtB)];
}

export function liquidityForAmounts(sqrtP: bigint, sqrtA: bigint, sqrtB: bigint, amount0: bigint, amount1: bigint): bigint {
  if (sqrtA > sqrtB) [sqrtA, sqrtB] = [sqrtB, sqrtA];
  const l0 = (lo: bigint, hi: bigint) => mulDiv(amount0, mulDiv(lo, hi, Q96), hi - lo);
  const l1 = (lo: bigint, hi: bigint) => mulDiv(amount1, Q96, hi - lo);
  if (sqrtP <= sqrtA) return l0(sqrtA, sqrtB);
  if (sqrtP < sqrtB) {
    const x = l0(sqrtP, sqrtB);
    const y = l1(sqrtA, sqrtP);
    return x < y ? x : y;
  }
  return l1(sqrtA, sqrtB);
}

/** RebalanceMath.movedBps */
export function movedBps(oldLower: number, oldUpper: number, oldL: bigint, newLower: number, newUpper: number, newL: bigint): bigint {
  if (oldL === 0n || oldUpper <= oldLower) return 0n;
  const oldWidth = BigInt(oldUpper - oldLower);
  const lo = Math.max(oldLower, newLower);
  const hi = Math.min(oldUpper, newUpper);
  const overlap = BigInt(hi > lo ? hi - lo : 0);
  let lost = oldL * (oldWidth - overlap);
  if (newL < oldL) lost += (oldL - newL) * overlap;
  return mulDiv(lost, BPS, oldL * oldWidth);
}

/** RebalanceMath.swapToRatio */
export function swapToRatio(amount0: bigint, amount1: bigint, sqrtP: bigint, sqrtA: bigint, sqrtB: bigint): { zeroForOne: boolean; amountIn: bigint } {
  if (sqrtP <= sqrtA) return { zeroForOne: false, amountIn: amount1 };
  if (sqrtP >= sqrtB) return { zeroForOne: true, amountIn: amount0 };
  const u0 = mulDiv(Q96, sqrtB - sqrtP, mulDiv(sqrtP, sqrtB, Q96));
  const u1 = sqrtP - sqrtA;
  const u0v = token0InToken1(u0, sqrtP);
  const total = value(amount0, amount1, sqrtP);
  if (total === 0n) return { zeroForOne: false, amountIn: 0n };
  const target1 = mulDiv(total, u1, u0v + u1);
  if (amount1 > target1) return { zeroForOne: false, amountIn: amount1 - target1 };
  let sell0 = token1InToken0(target1 - amount1, sqrtP);
  if (sell0 > amount0) sell0 = amount0;
  return { zeroForOne: true, amountIn: sell0 };
}

export function virtualReserves(liquidity: bigint, sqrtP: bigint): [bigint, bigint] {
  return [mulDiv(liquidity, Q96, sqrtP), mulDiv(liquidity, sqrtP, Q96)];
}

/** AlphaLedger.index: E = NAV / HODL (1e18). */
export function alphaIndex(nav: bigint, hodl: bigint): bigint {
  return hodl === 0n ? ONE : mulDiv(nav, ONE, hodl);
}

/** AlphaLedger.performanceFee */
export function performanceFee(e: bigint, hwm: bigint, feeBps: bigint, nav: bigint, hodl: bigint, supply: bigint): { feeShares: bigint; eNet: bigint } {
  if (e <= hwm || supply === 0n) return { feeShares: 0n, eNet: hwm };
  if (feeBps === 0n) return { feeShares: 0n, eNet: e };
  const feeIndex = mulDiv(e - hwm, feeBps, BPS);
  const feeValue = mulDiv(feeIndex, hodl, ONE);
  if (feeValue === 0n || feeValue >= nav) return { feeShares: 0n, eNet: hwm };
  const feeShares = mulDiv(supply, feeValue, nav - feeValue);
  if (feeShares === 0n) return { feeShares: 0n, eNet: hwm };
  return { feeShares, eNet: e - feeIndex };
}

export function impactCap(virtualReserve1: bigint, thresholdBps: number, typicalSwapBps: number): bigint {
  return mulDiv(virtualReserve1, BigInt(thresholdBps), 2n * BigInt(typicalSwapBps));
}

export function formatUnits(x: bigint, decimals: number, maxFrac = 4): string {
  const neg = x < 0n;
  if (neg) x = -x;
  const base = 10n ** BigInt(decimals);
  const whole = x / base;
  let frac = (x % base).toString().padStart(decimals, '0').slice(0, maxFrac).replace(/0+$/, '');
  return `${neg ? '-' : ''}${whole.toLocaleString('en-US')}${frac ? '.' + frac : ''}`;
}

export function parseUnits(s: string, decimals: number): bigint {
  const [w, f = ''] = s.trim().replace(/,/g, '').split('.');
  return BigInt(w || '0') * 10n ** BigInt(decimals) + BigInt((f + '0'.repeat(decimals)).slice(0, decimals) || '0');
}
