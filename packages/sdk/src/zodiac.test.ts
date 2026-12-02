import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { decodeFunctionData } from 'viem';
import { rolesAbi } from 'zodiac-roles-sdk';
import { compileMandateToRoles, conditionExtra, coverage, toSafeTransactionBuilder } from './zodiac.js';
import { FIXTURE_ADDRESSES, FIXTURE_MANDATE } from '../scripts/zodiac-fixture-data.js';

const ctx = {
  chainId: 8453,
  roleName: 'qorvex-curator',
  feeTiers: [500, 3000],
  allowanceStart: 1_760_000_000n,
  ...FIXTURE_ADDRESSES,
};

describe('mandate → Zodiac Roles compiler', () => {
  const policy = compileMandateToRoles(FIXTURE_MANDATE, ctx);

  it('matches the fixture applied on-chain by test/ZodiacRoles.t.sol', () => {
    const fixture = JSON.parse(
      readFileSync(new URL('../../../contracts/test/fixtures/zodiac/policy.json', import.meta.url), 'utf8'),
    );
    expect(fixture.roleKey).toBe(policy.roleKey);
    expect(fixture.calls).toEqual(policy.calls.map((c) => c.data));
  });

  it('scopes the pair tokens, position manager and router', () => {
    const scoped = policy.targets.map((t) => t.address.toLowerCase()).sort();
    expect(scoped).toEqual(
      [FIXTURE_ADDRESSES.token0, FIXTURE_ADDRESSES.token1, FIXTURE_ADDRESSES.positionManager, FIXTURE_ADDRESSES.swapRouter]
        .map((a) => a.toLowerCase())
        .sort(),
    );
    const npm = policy.targets.find((t) => t.address.toLowerCase() === FIXTURE_ADDRESSES.positionManager.toLowerCase())!;
    expect(npm.functions).toHaveLength(5); // mint, increase, decrease, collect, burn
  });

  it('emits scope/allowance/assign calls decodable with the Roles ABI', () => {
    const names = policy.calls.map((c) => decodeFunctionData({ abi: rolesAbi as any, data: c.data }).functionName);
    expect(names.filter((n) => n === 'scopeTarget')).toHaveLength(4);
    expect(names.filter((n) => n === 'setAllowance')).toHaveLength(2);
    expect(names.at(-1)).toBe('assignRoles');
    expect(policy.calls.every((c) => c.to.toLowerCase() === FIXTURE_ADDRESSES.roles.toLowerCase())).toBe(true);
  });

  it('encodes allowances from the mandate frequency rules', () => {
    const [epoch, interval] = policy.allowances;
    expect(epoch.refill).toBe(BigInt(FIXTURE_MANDATE.maxRebalancesPerEpoch));
    expect(epoch.period).toBe(BigInt(FIXTURE_MANDATE.epochLength));
    expect(interval.balance).toBe(1n);
    expect(interval.period).toBe(BigInt(FIXTURE_MANDATE.minRebalanceInterval));
  });

  it('packs custom-condition parameters into 12 bytes', () => {
    expect(conditionExtra(1, [{ bytes: 3, value: 200 }, { bytes: 3, value: 4000 }, { bytes: 2, value: 2000 }, { bytes: 2, value: 600 }])).toBe(
      '0x010000c8000fa007d0025800',
    );
    expect(() => conditionExtra(4, [{ bytes: 2, value: 70_000 }])).toThrow();
  });

  it('reports every mandate field', () => {
    const rules = new Set(coverage(FIXTURE_MANDATE).map((c) => c.rule));
    for (const k of Object.keys(FIXTURE_MANDATE)) expect(rules.has(k as any)).toBe(true);
  });

  it('exports a Safe Transaction Builder batch', () => {
    const batch = toSafeTransactionBuilder(policy, ctx);
    expect(batch.chainId).toBe('8453');
    expect(batch.transactions).toHaveLength(policy.calls.length);
  });

  it('rejects unsorted pairs', () => {
    expect(() => compileMandateToRoles(FIXTURE_MANDATE, { ...ctx, token0: ctx.token1, token1: ctx.token0 })).toThrow();
  });
});
