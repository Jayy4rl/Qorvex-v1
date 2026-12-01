import type { Mandate } from './types.js';

export interface PricePoint {
  t: number; // unix seconds
  price: number; // token1 per token0 in human units (e.g. USDC per WETH); ticks are derived from it
  volume1?: number; // traded volume in token1 units in the interval (for fee income); optional
}

export interface BacktestResult {
  rebalances: number;
  rejectedByMandate: number;
  costPaid: number; // token1, swap fees paid by the vault
  feesEarned: number; // token1, LP fees
  finalValue: number;
  hodlValue: number;
  alphaIndex: number; // finalValue / hodlValue
  feeDrag: number; // performance fee taken, token1
  timeInRangePct: number;
  maxDrawdownPct: number;
}

/**
 * Mandate backtester for the curator console (PRD §7.1 step 1, §8.2 "Build the mandate"): replays a price
 * series with a re-centring strategy that rebalances only when the price leaves the middle of the range and the
 * mandate allows it (interval, per-epoch count, size). Concentrated-liquidity value follows the standard
 * constant-liquidity formulas; fee income is the vault's share of `volume1 * poolFee` while in range.
 */
export function backtestMandate(
  series: PricePoint[],
  m: Mandate,
  opts: { halfWidthTicks: number; poolFeePips: number; venueFeePips: number; liquidityShare: number; initialValue: number },
): BacktestResult {
  if (series.length < 2) throw new Error('need at least two price points');
  const tick = (p: number) => Math.log(p) / Math.log(1.0001);
  const sqrt = (t: number) => Math.sqrt(1.0001 ** t);
  const p0 = series[0].price;
  // Start 50/50 in value.
  let x = opts.initialValue / 2 / p0;
  let y = opts.initialValue / 2;
  const hodlX = x;
  const hodlY = y;
  let lo = tick(p0) - opts.halfWidthTicks;
  let hi = tick(p0) + opts.halfWidthTicks;
  let L = 0;
  const deploy = (p: number) => {
    const sp = Math.sqrt(p);
    const sa = sqrt(lo);
    const sb = sqrt(hi);
    // re-ratio at price p, paying the venue fee on the swapped value
    const v = x * p + y;
    const ux = (sb - sp) / (sp * sb);
    const uy = sp - sa;
    const target1 = (v * uy) / (ux * p + uy);
    const swapValue = Math.abs(y - target1);
    const cost = (swapValue * opts.venueFeePips) / 1e6;
    const vNet = v - cost;
    L = vNet / (ux * p + uy);
    x = 0;
    y = 0;
    return cost;
  };
  const posAmounts = (p: number): [number, number] => {
    const sp = Math.min(Math.max(Math.sqrt(p), sqrt(lo)), sqrt(hi));
    return [(L * (sqrt(hi) - sp)) / (sp * sqrt(hi)), L * (sp - sqrt(lo))];
  };
  const posValue = (p: number) => {
    const [ax, ay] = posAmounts(p);
    return ax * p + ay;
  };
  let costPaid = deploy(p0);
  let fees = 0;
  let feesTotal = 0;
  let rebalances = 0;
  let rejected = 0;
  let lastReb = series[0].t;
  let epochStart = series[0].t;
  let epochCount = 0;
  let inRange = 0;
  let peak = 1;
  let maxDd = 0;
  let hwm = 1;
  let feeDrag = 0;
  let idle = 0;

  for (let i = 1; i < series.length; i++) {
    const { t, price, volume1 = 0 } = series[i];
    const tk = tick(price);
    const isIn = tk >= lo && tk < hi;
    if (isIn) {
      inRange++;
      const f = volume1 * (opts.poolFeePips / 1e6) * opts.liquidityShare;
      fees += f;
      feesTotal += f;
    }
    while (t >= epochStart + m.epochLength) {
      epochStart += m.epochLength;
      epochCount = 0;
      // epoch checkpoint: fee on alpha above the high-water mark
      const nav = posValue(price) + fees + idle;
      const hodl = hodlX * price + hodlY;
      const e = nav / hodl;
      if (e > hwm) {
        const f = ((e - hwm) * m.performanceFeeBps) / 10_000;
        feeDrag += f * hodl;
        idle -= f * hodl;
        hwm = e - f;
      }
    }
    const centre = (lo + hi) / 2;
    const half = (hi - lo) / 2;
    const offsetBps = (Math.abs(tk - centre) / half) * 10_000;
    if (offsetBps > m.maxCenterOffsetBps) {
      const allowed = t >= lastReb + m.minRebalanceInterval && epochCount < m.maxRebalancesPerEpoch;
      if (!allowed) {
        rejected++;
      } else {
        // remove the position (token amounts at the current price) and collect fees, then re-centre:
        // only the imbalance is swapped, exactly like the vault's re-ratio.
        const [ax, ay] = posAmounts(price);
        x = ax;
        y = ay + fees;
        fees = 0;
        lo = tk - opts.halfWidthTicks;
        hi = tk + opts.halfWidthTicks;
        costPaid += deploy(price);
        rebalances++;
        epochCount++;
        lastReb = t;
      }
    }
    const e = (posValue(price) + fees + idle) / (hodlX * price + hodlY);
    peak = Math.max(peak, e);
    maxDd = Math.max(maxDd, (peak - e) / peak);
  }
  const last = series[series.length - 1].price;
  const finalValue = posValue(last) + fees + idle;
  const hodlValue = hodlX * last + hodlY;
  return {
    rebalances,
    rejectedByMandate: rejected,
    costPaid,
    feesEarned: feesTotal,
    finalValue,
    hodlValue,
    alphaIndex: finalValue / hodlValue,
    feeDrag,
    timeInRangePct: (inRange / (series.length - 1)) * 100,
    maxDrawdownPct: maxDd * 100,
  };
}
