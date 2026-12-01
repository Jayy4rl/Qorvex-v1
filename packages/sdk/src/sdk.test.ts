import { describe, expect, it } from 'vitest';
import {
  getSqrtPriceAtTick,
  movedBps,
  swapToRatio,
  performanceFee,
  alphaIndex,
  impactCap,
  amountsForLiquidity,
  liquidityForAmounts,
  value,
  Q96,
} from './math.js';
import { defaultEthUsdcMandate, describeMandate, diffMandate, preflightIntent } from './mandate.js';
import { backtestMandate } from './backtest.js';
import { intentDigest, serializeIntent, deserializeIntent } from './intents.js';
import { encodeV3ReportData } from './datastreams.js';
import type { VaultState } from './types.js';

describe('math parity with the contracts', () => {
  it('getSqrtPriceAtTick matches Uniswap TickMath', () => {
    expect(getSqrtPriceAtTick(0)).toBe(79228162514264337593543950336n);
    expect(getSqrtPriceAtTick(-887272)).toBe(4295128739n);
    expect(getSqrtPriceAtTick(887272)).toBe(1461446703485210103287273052203988822378723970342n);
    expect(getSqrtPriceAtTick(60)).toBe(79466191966197645195421774833n);
  });

  it('movedBps matches RebalanceMath tests', () => {
    expect(movedBps(-100, 100, 10n ** 18n, -100, 100, 10n ** 18n)).toBe(0n);
    expect(movedBps(-100, 100, 10n ** 18n, 0, 200, 10n ** 18n)).toBe(5000n);
    expect(movedBps(-100, 100, 10n ** 18n, 200, 400, 10n ** 18n)).toBe(10000n);
    expect(movedBps(-100, 100, 10n ** 18n, -200, 200, 5n * 10n ** 17n)).toBe(5000n);
    expect(movedBps(0, 0, 0n, -100, 100, 10n ** 18n)).toBe(0n);
  });

  it('swapToRatio leaves the range mix', () => {
    const sp = getSqrtPriceAtTick(0);
    const sa = getSqrtPriceAtTick(-600);
    const sb = getSqrtPriceAtTick(600);
    const { zeroForOne, amountIn } = swapToRatio(10n ** 18n, 0n, sp, sa, sb);
    expect(zeroForOne).toBe(true);
    // symmetric range at price 1 needs ~half in each token
    expect(Number(amountIn) / 1e18).toBeCloseTo(0.5, 2);
  });

  it('liquidity round trip', () => {
    const sp = getSqrtPriceAtTick(100);
    const sa = getSqrtPriceAtTick(-500);
    const sb = getSqrtPriceAtTick(700);
    const L = liquidityForAmounts(sp, sa, sb, 10n ** 18n, 10n ** 18n);
    const [a0, a1] = amountsForLiquidity(sp, sa, sb, L);
    expect(a0 <= 10n ** 18n && a1 <= 10n ** 18n).toBe(true);
    expect(a0 === 10n ** 18n - 1n || a1 >= 10n ** 18n - 10n ** 12n || a0 >= 10n ** 18n - 10n ** 12n).toBe(true);
  });

  it('performance fee only above the high-water mark, worth feeBps of the excess', () => {
    const one = 10n ** 18n;
    expect(performanceFee(one, one, 1000n, 100n, 100n, 100n).feeShares).toBe(0n);
    const hodl = 1_000_000n * 10n ** 6n;
    const e = (one * 102n) / 100n;
    const nav = (e * hodl) / one;
    const supply = 10n ** 24n;
    const { feeShares, eNet } = performanceFee(e, one, 1000n, nav, hodl, supply);
    const managerValue = (nav * feeShares) / (supply + feeShares);
    expect(Number(managerValue)).toBeCloseTo(Number(((nav - hodl) * 1000n) / 10000n), -3);
    expect(eNet).toBe(e - ((e - one) * 1000n) / 10000n);
    expect(alphaIndex(nav, hodl)).toBe(e);
  });

  it('impact cap', () => {
    expect(impactCap(10_000_000n * 10n ** 6n, 25, 1000)).toBe(125_000n * 10n ** 6n);
  });

  it('value at price', () => {
    expect(value(10n ** 18n, 0n, Q96)).toBe(10n ** 18n);
  });
});

describe('mandate', () => {
  const m = defaultEthUsdcMandate(10, 10n ** 12n);
  it('describes in plain language', () => {
    const t = describeMandate(m);
    expect(t[0]).toContain('6 times');
    expect(t.join(' ')).toContain('±2.02%');
  });
  it('classifies risk like MandateLib', () => {
    expect(diffMandate(m, { ...m, maxMoveBps: 4000 }).immediate).toBe(true);
    expect(diffMandate(m, { ...m, priceToleranceBps: 80 }).immediate).toBe(false);
    expect(diffMandate(m, { ...m, twapWindow: 1200 }).immediate).toBe(false);
    expect(diffMandate(m, { ...m, performanceFeeBps: 500 }).immediate).toBe(true);
  });
  it('preflights an intent', () => {
    const sp = getSqrtPriceAtTick(-200000);
    const v = {
      poolKey: { currency0: '0x', currency1: '0x', fee: 500, tickSpacing: 10, hooks: '0x' },
      mandate: m,
      idle0: 10n ** 18n,
      idle1: 3000n * 10n ** 6n,
      liquidity: 0n,
      tickLower: 0,
      tickUpper: 0,
      lastRebalanceAt: 0n,
      rebalancesThisEpoch: 0,
      movedBpsThisEpoch: 0,
      frozenUntil: 0n,
      spotTick: -200000,
      sqrtPriceX96: sp,
      consensus: { ok: true, reason: 0, spotTick: -200000, twapTick: -200000, oracleTick: -200000, refTick: -200000, refSqrtPriceX96: sp },
    } as unknown as VaultState;
    const intent = { vault: '0x0000000000000000000000000000000000000001', poolId: '0x00', tickLower: -200300, tickUpper: -199700, maxSlippageBps: 30, minFeeOutBps: 0, validAfter: 0n, validUntil: 10n ** 12n, nonce: 1n } as any;
    const ok = preflightIntent(intent, v, 100, { liquidity: 10n ** 20n, sqrtPriceX96: sp, fee: 500 });
    expect(ok.checks.find((c) => c.rule === 'Range width')!.pass).toBe(true);
    expect(ok.ok).toBe(true);
    const narrow = preflightIntent({ ...intent, tickLower: -200100, tickUpper: -199900 }, v, 100, { liquidity: 10n ** 20n, sqrtPriceX96: sp, fee: 500 });
    expect(narrow.ok).toBe(false);
    const offCentre = preflightIntent({ ...intent, tickLower: -200050, tickUpper: -199450 }, v, 100, { liquidity: 10n ** 20n, sqrtPriceX96: sp, fee: 500 });
    expect(offCentre.checks.find((c) => c.rule === 'Reference price near centre')!.pass).toBe(false);
  });
});

describe('backtest', () => {
  it('re-centres within the mandate and reports alpha', () => {
    const series = Array.from({ length: 24 * 30 }, (_, i) => ({ t: i * 3600, price: 3000 * (1 + 0.05 * Math.sin(i / 50)), volume1: 100_000 }));
    const r = backtestMandate(series, defaultEthUsdcMandate(10, 10n ** 12n), { halfWidthTicks: 300, poolFeePips: 500, venueFeePips: 500, liquidityShare: 0.2, initialValue: 1_000_000 });
    expect(r.rebalances).toBeGreaterThan(0);
    expect(r.rebalances).toBeLessThanOrEqual(30 * 6);
    expect(r.timeInRangePct).toBeGreaterThan(50);
    expect(r.alphaIndex).toBeGreaterThan(0.9);
  });
});

describe('intents & reports', () => {
  it('serializes intents losslessly', () => {
    const i = { vault: '0x0000000000000000000000000000000000000001' as const, poolId: ('0x' + '11'.repeat(32)) as `0x${string}`, tickLower: -10, tickUpper: 10, maxSlippageBps: 1, minFeeOutBps: 0, validAfter: 1n, validUntil: 2n, nonce: 2n ** 70n };
    expect(deserializeIntent(JSON.parse(JSON.stringify(serializeIntent(i))))).toEqual(i);
    expect(intentDigest(31337, '0x0000000000000000000000000000000000000002', i)).toMatch(/^0x[0-9a-f]{64}$/);
  });
  it('encodes v3 report data with the schema prefix intact', () => {
    const feed = '0x000359843a543ee2fe414dc14c7e7920ef10f4372990b79d6361cdc0dd1ba782';
    const data = encodeV3ReportData(feed, 3000n * 10n ** 18n, 1_700_000_000);
    expect(data.slice(0, 66)).toBe(feed);
    expect(data.length).toBe(2 + 9 * 64);
  });
});
