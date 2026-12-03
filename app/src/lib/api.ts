import { parseDeployment, type Deployment } from '@qorvex/sdk';

export const API_URL = (import.meta.env.VITE_API_URL as string | undefined) ?? 'http://localhost:8787';
export const RPC_URL = (import.meta.env.VITE_RPC_URL as string | undefined) ?? 'http://127.0.0.1:8545';

/** Revive bigints serialized as strings for known numeric fields. */
const BIG = new Set([
  'totalSupply', 'idle0', 'idle1', 'reserved0', 'reserved1', 'liquidity', 'basket0', 'basket1', 'highWaterMark', 'peakAlpha', 'epoch', 'epochStart',
  'lastRebalanceAt', 'lastCuratorEpoch', 'frozenUntil', 'bondShares', 'capacityCap', 'pendingSeniorShares', 'pendingJuniorShares', 'sqrtPriceX96',
  'refSqrtPriceX96', 'vaultValue', 'basketValue', 'alphaIndex', 'tvl', 'cap', 'maxTvl', 'shares', 'positionValue', 'hodlValue', 'deposited0', 'deposited1',
  // share classes (/vaults/:addr/classes)
  'supply', 'pool', 'poolShares', 'size', 'marginAssets', 'classValue', 'exposure0', 'netDelta0',
]);
const revive = (_k: string, v: unknown) => (typeof v === 'string' && BIG.has(_k) && /^-?\d+$/.test(v) ? BigInt(v) : v);

export async function api<T = any>(path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(API_URL + path, { ...init, headers: { 'content-type': 'application/json', ...(init?.headers ?? {}) } });
  const text = await res.text();
  const body = text ? JSON.parse(text, revive) : undefined;
  if (!res.ok) throw new Error(body?.error ?? `${res.status}`);
  return body as T;
}

export async function loadDeployment(): Promise<Deployment> {
  return parseDeployment(await api('/deployment'));
}
