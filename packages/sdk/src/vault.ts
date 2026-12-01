import type { Address, Hex, PublicClient } from 'viem';
import { QorvexVaultAbi, QorvexRegistryAbi, PriceGuardAbi, PassportAttesterAbi } from './abis/index.js';
import type { Mandate, PoolKey, PriceConsensus, VaultState, Deployment } from './types.js';
import { alphaIndex } from './math.js';

const POOL_MANAGER_ABI = [
  {
    type: 'function',
    name: 'extsload',
    stateMutability: 'view',
    inputs: [{ name: 'slot', type: 'bytes32' }],
    outputs: [{ name: '', type: 'bytes32' }],
  },
] as const;

import { encodeAbiParameters, keccak256, parseAbiParameters, pad, toHex } from 'viem';

/** StateLibrary.getSlot0 via extsload (pools mapping at slot 6 of PoolManager). */
export async function readSlot0(client: PublicClient, poolManager: Address, poolId: Hex) {
  const slot = keccak256(encodeAbiParameters(parseAbiParameters('bytes32, uint256'), [poolId, 6n]));
  const word = BigInt(await client.readContract({ address: poolManager, abi: POOL_MANAGER_ABI, functionName: 'extsload', args: [slot] }));
  const sqrtPriceX96 = word & ((1n << 160n) - 1n);
  let tick = Number((word >> 160n) & 0xffffffn);
  if (tick >= 0x800000) tick -= 0x1000000;
  return { sqrtPriceX96, tick };
}

/** Active in-range liquidity of a pool (pools[id].liquidity at slot offset 3). */
export async function readPoolLiquidity(client: PublicClient, poolManager: Address, poolId: Hex): Promise<bigint> {
  const base = BigInt(keccak256(encodeAbiParameters(parseAbiParameters('bytes32, uint256'), [poolId, 6n])));
  const slot = pad(toHex(base + 3n), { size: 32 });
  const word = BigInt(await client.readContract({ address: poolManager, abi: POOL_MANAGER_ABI, functionName: 'extsload', args: [slot] }));
  return word & ((1n << 128n) - 1n);
}

/** One multicall-backed snapshot of everything the apps show for a vault. */
export async function readVaultState(client: PublicClient, d: Deployment, vault: Address): Promise<VaultState> {
  const c = (functionName: string, args: any[] = []) => ({ address: vault, abi: QorvexVaultAbi, functionName, args }) as any;
  const names = [
    'name', 'poolKey', 'poolId', 'totalSupply', 'idle0', 'idle1', 'reserved0', 'reserved1', 'liquidity', 'tickLower', 'tickUpper',
    'basket0', 'basket1', 'highWaterMark', 'peakAlpha', 'epoch', 'epochStart', 'lastRebalanceAt', 'lastCuratorEpoch', 'frozenUntil',
    'rebalancesThisEpoch', 'rejectionsThisEpoch', 'movedBpsThisEpoch', 'bondShares', 'capacityCap', 'pendingSeniorShares', 'pendingJuniorShares',
  ];
  // Plain parallel reads (no Multicall3 dependency, so this works on any chain incl. a fresh anvil).
  const res = await Promise.all([
    ...names.map((n) => client.readContract(c(n))),
    client.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'mandateOf', args: [vault] } as any),
    client.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'vaultInfo', args: [vault] } as any),
  ]);
  const r: Record<string, any> = {};
  names.forEach((n, i) => (r[n] = res[i]));
  const mandateRaw = res[names.length] as any;
  const info = res[names.length + 1] as any;
  const pk = r.poolKey as PoolKey;
  const mandate = normalizeMandate(mandateRaw);
  const slot0 = await readSlot0(client, d.poolManager, r.poolId);
  const cons = (await client.readContract({
    address: d.priceGuard,
    abi: PriceGuardAbi,
    functionName: 'consensus',
    args: [pk, mandate.priceToleranceBps, mandate.twapWindow] as any,
  })) as any;
  const consensus: PriceConsensus = {
    ok: cons.ok,
    reason: Number(cons.reason),
    spotTick: Number(cons.spotTick),
    twapTick: Number(cons.twapTick),
    oracleTick: Number(cons.oracleTick),
    refTick: Number(cons.refTick),
    refSqrtPriceX96: BigInt(cons.refSqrtPriceX96),
  };
  const priceForValue = consensus.ok ? consensus.refSqrtPriceX96 : slot0.sqrtPriceX96;
  const [vaultValue, basketValue] = (await client.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'valuesAt', args: [priceForValue] })) as [bigint, bigint];
  const tier = Number(await client.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'tierOf', args: [info[0]] }));
  return {
    address: vault,
    name: r.name,
    poolKey: { ...pk, fee: Number(pk.fee), tickSpacing: Number(pk.tickSpacing) },
    poolId: r.poolId,
    totalSupply: r.totalSupply,
    idle0: r.idle0,
    idle1: r.idle1,
    reserved0: r.reserved0,
    reserved1: r.reserved1,
    liquidity: r.liquidity,
    tickLower: Number(r.tickLower),
    tickUpper: Number(r.tickUpper),
    basket0: r.basket0,
    basket1: r.basket1,
    highWaterMark: r.highWaterMark,
    peakAlpha: r.peakAlpha,
    epoch: r.epoch,
    epochStart: r.epochStart,
    lastRebalanceAt: r.lastRebalanceAt,
    lastCuratorEpoch: r.lastCuratorEpoch,
    frozenUntil: r.frozenUntil,
    rebalancesThisEpoch: Number(r.rebalancesThisEpoch),
    rejectionsThisEpoch: Number(r.rejectionsThisEpoch),
    movedBpsThisEpoch: Number(r.movedBpsThisEpoch),
    bondShares: r.bondShares,
    capacityCap: r.capacityCap,
    pendingSeniorShares: r.pendingSeniorShares,
    pendingJuniorShares: r.pendingJuniorShares,
    mandate,
    curator: info[0],
    curatorKey: info[1],
    sentinel: info[2],
    spotTick: slot0.tick,
    sqrtPriceX96: slot0.sqrtPriceX96,
    consensus,
    vaultValue,
    basketValue,
    alphaIndex: alphaIndex(vaultValue, basketValue),
    tier,
  };
}

export function normalizeMandate(m: any): Mandate {
  const out: any = {};
  for (const [k, v] of Object.entries(m)) out[k] = k === 'maxTvl' ? BigInt(v as any) : Number(v);
  return out as Mandate;
}
