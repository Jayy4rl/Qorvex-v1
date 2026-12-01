import { formatUnits, priceFromTick } from '@qorvex/sdk';
import type { Deployment } from '@qorvex/sdk';

export const short = (a?: string) => (a ? `${a.slice(0, 6)}…${a.slice(-4)}` : '—');
export const bps = (x: number | null | undefined, digits = 2) => (x === null || x === undefined ? '—' : `${x >= 0 ? '+' : ''}${(x / 100).toFixed(digits)}%`);
export const pctOf = (a: bigint, b: bigint) => (b === 0n ? 0 : Number((a * 10_000n) / b) / 100);
export const alpha = (e: bigint) => (Number(e) / 1e18).toFixed(4);
/** Chain time (block timestamp) kept current by the layout; local chains can run ahead of wall-clock time. */
let chainNow = 0;
export const setChainNow = (t: number) => {
  chainNow = t;
};
export const ago = (ts: number) => {
  const now = chainNow || Math.floor(Date.now() / 1000);
  const s = Math.max(0, now - Number(ts));
  if (s < 90) return `${s}s ago`;
  if (s < 5400) return `${Math.round(s / 60)}m ago`;
  if (s < 172800) return `${Math.round(s / 3600)}h ago`;
  return `${Math.round(s / 86400)}d ago`;
};
export const dateTime = (ts: number | bigint) => new Date(Number(ts) * 1000).toLocaleString();

/** Token metadata for the pair (decimals/symbols come from the deployment's ordering). */
export function pair(d: Deployment) {
  const t0 = d.wethIsToken0 ? { symbol: 'WETH', decimals: 18, address: d.weth } : { symbol: 'USDC', decimals: 6, address: d.usdc };
  const t1 = d.wethIsToken0 ? { symbol: 'USDC', decimals: 6, address: d.usdc } : { symbol: 'WETH', decimals: 18, address: d.weth };
  return { t0, t1, label: 'WETH / USDC' };
}

/** USD value of a token1-denominated amount (token1 is USDC, or WETH converted at `ethUsd`). */
export function usd(d: Deployment, amount1: bigint, ethUsd: number): string {
  const v = d.wethIsToken0 ? Number(amount1) / 1e6 : (Number(amount1) / 1e18) * ethUsd;
  return '$' + v.toLocaleString('en-US', { maximumFractionDigits: v < 100 ? 2 : 0 });
}

/** ETH/USD implied by a pool tick. */
export function ethUsdFromTick(d: Deployment, tick: number): number {
  const p = priceFromTick(tick, d.wethIsToken0 ? 18 : 6, d.wethIsToken0 ? 6 : 18);
  return d.wethIsToken0 ? p : 1 / p;
}

export const fmt = (x: bigint, decimals: number, frac = 4) => formatUnits(x, decimals, frac);
