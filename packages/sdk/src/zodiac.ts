/**
 * Mandate → Zodiac Roles compiler (PRD §4 "Mandate": "the same mandate object can also compile into a Zodiac Roles
 * policy, so one rulebook governs a curator's Safe-held positions on other venues"; release 4).
 *
 * Given a Qorvex mandate and a Safe running the Zodiac Roles modifier (v2.1), this produces the permission set for a
 * curator role over the Safe's Uniswap v3 positions on the same pair, and the exact Roles calls that apply it. Rules
 * that Roles' built-in operators can express (pair, fee tiers, recipients, approvals, call budgets) use them; the
 * relative rules (range width and centring against a TWAP, liquidity moved per rebalance, swap size against pool
 * depth, slippage against a TWAP) are delegated to the on-chain `MandateRolesCondition` custom condition. Rules that
 * only make sense inside a Qorvex vault are reported as not applicable.
 */
import {
  c,
  encodeKey,
  flattenCondition,
  processPermissions,
  rolesAbi,
  Clearance,
  Operator,
  ParameterType,
  type Condition,
  type Permission,
  type Target,
} from 'zodiac-roles-sdk';
import { encodeFunctionData, getAddress, keccak256, toHex, type Address, type Hex } from 'viem';
import type { Mandate } from './types.js';

export const MANDATE_CONDITION_MODE = { MINT_RANGE: 1, INCREASE_RANGE: 2, DECREASE_CAP: 3, SWAP: 4 } as const;

const MINT_PARAMS =
  'tuple(address token0,address token1,uint24 fee,int24 tickLower,int24 tickUpper,uint256 amount0Desired,uint256 amount1Desired,uint256 amount0Min,uint256 amount1Min,address recipient,uint256 deadline)';
const INCREASE_PARAMS =
  'tuple(uint256 tokenId,uint256 amount0Desired,uint256 amount1Desired,uint256 amount0Min,uint256 amount1Min,uint256 deadline)';
const DECREASE_PARAMS = 'tuple(uint256 tokenId,uint128 liquidity,uint256 amount0Min,uint256 amount1Min,uint256 deadline)';
const COLLECT_PARAMS = 'tuple(uint256 tokenId,address recipient,uint128 amount0Max,uint128 amount1Max)';
const SWAP_PARAMS =
  'tuple(address tokenIn,address tokenOut,uint24 fee,address recipient,uint256 amountIn,uint256 amountOutMinimum,uint160 sqrtPriceLimitX96)';

export interface RolesCompileContext {
  chainId: number;
  /** The Safe (Roles avatar and target). */
  avatar: Address;
  /** The Roles v2.1 modifier enabled on the Safe. */
  roles: Address;
  /** Human-readable role name; encoded with the SDK's `encodeKey`. */
  roleName: string;
  /** Curator address that receives the role. */
  member: Address;
  token0: Address;
  token1: Address;
  /** Uniswap v3 fee tiers the curator may use. */
  feeTiers: number[];
  /** Uniswap v3 NonfungiblePositionManager. */
  positionManager: Address;
  /** Uniswap SwapRouter02. */
  swapRouter: Address;
  /** Deployed MandateRolesCondition (bound to the same v3 factory / position manager). */
  condition: Address;
  /** Unix time the allowance periods start from (defaults to now). */
  allowanceStart?: bigint;
}

export type Enforcement = 'roles-operator' | 'custom-condition' | 'roles-allowance' | 'not-applicable';

export interface CoverageEntry {
  rule: keyof Mandate | 'pair' | 'recipients' | 'approvals';
  enforcement: Enforcement;
  detail: string;
}

export interface RolesAllowance {
  key: Hex;
  name: string;
  balance: bigint;
  maxRefill: bigint;
  refill: bigint;
  period: bigint;
  timestamp: bigint;
}

export interface RolesCall {
  to: Address;
  value: '0';
  data: Hex;
  description: string;
}

export interface CompiledRolesPolicy {
  roleKey: Hex;
  permissions: Permission[];
  targets: Target[];
  allowances: RolesAllowance[];
  coverage: CoverageEntry[];
  /** Calls to the Roles modifier, to be executed by its owner (normally the Safe itself). */
  calls: RolesCall[];
}

/** Allowance keys are bytes32; derived from the role so several curators can share a Safe. */
export function allowanceKey(roleName: string, name: string): Hex {
  return keccak256(toHex(`qorvex:${roleName}:${name}`));
}

/** Builds the 12-byte `extra` for a MandateRolesCondition node. */
export function conditionExtra(mode: number, fields: { bytes: number; value: number }[]): Hex {
  let hex = mode.toString(16).padStart(2, '0');
  for (const f of fields) {
    if (f.value < 0 || f.value >= 2 ** (8 * f.bytes)) throw new Error(`condition field out of range: ${f.value}`);
    hex += f.value.toString(16).padStart(f.bytes * 2, '0');
  }
  if (hex.length > 24) throw new Error('extra exceeds 12 bytes');
  return `0x${hex.padEnd(24, '0')}`;
}

/** A Roles `Custom` node on a static parameter: compValue = adapter (20 bytes) ‖ extra (12 bytes). */
function custom(adapter: Address, extra: Hex) {
  return (): Condition => ({
    paramType: ParameterType.Static,
    operator: Operator.Custom,
    compValue: `0x${adapter.slice(2).toLowerCase()}${extra.slice(2)}` as Hex,
  });
}

function oneOf(values: (string | number | bigint)[]) {
  return values.length === 1 ? c.eq(values[0]) : (c.or as (...b: unknown[]) => ReturnType<typeof c.eq>)(...values.map((v) => c.eq(v)));
}

function u16(v: number, name: string): number {
  if (v > 0xffff) throw new Error(`${name} does not fit the condition encoding`);
  return v;
}

export function compileMandateToRoles(m: Mandate, ctx: RolesCompileContext): CompiledRolesPolicy {
  const token0 = getAddress(ctx.token0);
  const token1 = getAddress(ctx.token1);
  if (BigInt(token0) >= BigInt(token1)) throw new Error('token0 must sort below token1');
  if (ctx.feeTiers.length === 0) throw new Error('at least one fee tier');
  const npm = getAddress(ctx.positionManager);
  const router = getAddress(ctx.swapRouter);
  const adapter = getAddress(ctx.condition);
  const roleKey = encodeKey(ctx.roleName) as Hex;
  const twap = u16(m.twapWindow, 'twapWindow');

  const epochKey = allowanceKey(ctx.roleName, 'rebalances-per-epoch');
  const intervalKey = allowanceKey(ctx.roleName, 'rebalance-interval');
  const start = ctx.allowanceStart ?? BigInt(Math.floor(Date.now() / 1000));

  const rangeExtra = (mode: number) =>
    conditionExtra(mode, [
      { bytes: 3, value: m.minWidthTicks },
      { bytes: 3, value: m.maxWidthTicks },
      { bytes: 2, value: u16(m.maxCenterOffsetBps, 'maxCenterOffsetBps') },
      { bytes: 2, value: twap },
    ]);

  const permissions: Permission[] = [
    // approvals: only to the position manager and the router
    ...[token0, token1].map((token) => ({
      targetAddress: token,
      signature: 'approve(address,uint256)',
      condition: c.calldataMatches([oneOf([npm, router]), undefined], ['address', 'uint256']),
    })),
    {
      targetAddress: npm,
      signature: `mint(${MINT_PARAMS})`,
      condition: c.calldataMatches(
        [
          c.matches({
            token0: c.eq(token0),
            token1: c.eq(token1),
            fee: oneOf(ctx.feeTiers),
            tickLower: custom(adapter, rangeExtra(MANDATE_CONDITION_MODE.MINT_RANGE)),
            amount1Desired: c.lte(m.maxTvl),
            recipient: c.avatar,
          }),
        ],
        [MINT_PARAMS],
        { callWithinAllowance: epochKey },
      ),
    },
    {
      targetAddress: npm,
      signature: `increaseLiquidity(${INCREASE_PARAMS})`,
      condition: c.calldataMatches(
        [c.matches({ tokenId: custom(adapter, rangeExtra(MANDATE_CONDITION_MODE.INCREASE_RANGE)) })],
        [INCREASE_PARAMS],
      ),
    },
    {
      targetAddress: npm,
      signature: `decreaseLiquidity(${DECREASE_PARAMS})`,
      condition: c.calldataMatches(
        [
          c.matches({
            liquidity: custom(
              adapter,
              conditionExtra(MANDATE_CONDITION_MODE.DECREASE_CAP, [{ bytes: 2, value: u16(m.maxMoveBps, 'maxMoveBps') }]),
            ),
          }),
        ],
        [DECREASE_PARAMS],
        { callWithinAllowance: intervalKey },
      ),
    },
    {
      targetAddress: npm,
      signature: `collect(${COLLECT_PARAMS})`,
      condition: c.calldataMatches([c.matches({ recipient: c.avatar })], [COLLECT_PARAMS]),
    },
    { targetAddress: npm, signature: 'burn(uint256)' },
    {
      targetAddress: router,
      signature: `exactInputSingle(${SWAP_PARAMS})`,
      condition: c.calldataMatches(
        [
          c.matches({
            tokenIn: oneOf([token0, token1]),
            tokenOut: oneOf([token0, token1]),
            fee: oneOf(ctx.feeTiers),
            recipient: c.avatar,
            amountIn: custom(
              adapter,
              conditionExtra(MANDATE_CONDITION_MODE.SWAP, [
                { bytes: 2, value: u16(m.maxSwapBpsOfDepth, 'maxSwapBpsOfDepth') },
                { bytes: 2, value: u16(m.priceToleranceBps, 'priceToleranceBps') },
                { bytes: 2, value: twap },
              ]),
            ),
          }),
        ],
        [SWAP_PARAMS],
      ),
    },
  ];

  const { targets } = processPermissions(permissions);

  const allowances: RolesAllowance[] = [
    {
      key: epochKey,
      name: 'rebalances-per-epoch',
      balance: BigInt(m.maxRebalancesPerEpoch),
      maxRefill: BigInt(m.maxRebalancesPerEpoch),
      refill: BigInt(m.maxRebalancesPerEpoch),
      period: BigInt(m.epochLength),
      timestamp: start,
    },
    {
      key: intervalKey,
      name: 'rebalance-interval',
      balance: 1n,
      maxRefill: 1n,
      refill: 1n,
      period: BigInt(m.minRebalanceInterval),
      timestamp: start,
    },
  ];

  const roles = getAddress(ctx.roles);
  const call = (functionName: string, args: readonly unknown[], description: string): RolesCall => ({
    to: roles,
    value: '0',
    data: encodeFunctionData({ abi: rolesAbi as any, functionName, args } as any),
    description,
  });

  const calls: RolesCall[] = [];
  for (const t of targets) {
    const target = getAddress(t.address);
    if (t.clearance === Clearance.Target) {
      calls.push(call('allowTarget', [roleKey, target, t.executionOptions], `allow all calls to ${target}`));
      continue;
    }
    calls.push(call('scopeTarget', [roleKey, target], `scope ${target}`));
    for (const f of t.functions) {
      if (f.wildcarded || !f.condition) {
        calls.push(call('allowFunction', [roleKey, target, f.selector, f.executionOptions], `allow ${f.selector} on ${target}`));
      } else {
        const flat = flattenCondition(f.condition).map((n) => ({
          parent: n.parent,
          paramType: n.paramType,
          operator: n.operator,
          compValue: (n.compValue ?? '0x') as Hex,
        }));
        calls.push(
          call('scopeFunction', [roleKey, target, f.selector, flat, f.executionOptions], `scope ${f.selector} on ${target}`),
        );
      }
    }
  }
  for (const a of allowances) {
    calls.push(call('setAllowance', [a.key, a.balance, a.maxRefill, a.refill, a.period, a.timestamp], `allowance ${a.name}`));
  }
  calls.push(call('assignRoles', [getAddress(ctx.member), [roleKey], [true]], `assign role to ${ctx.member}`));

  return { roleKey, permissions, targets, allowances, coverage: coverage(m), calls };
}

export function coverage(m: Mandate): CoverageEntry[] {
  return [
    { rule: 'pair', enforcement: 'roles-operator', detail: 'mint/swap tokens must be the mandate pair' },
    { rule: 'recipients', enforcement: 'roles-operator', detail: 'mint, collect and swap outputs go to the Safe (EqualToAvatar)' },
    { rule: 'approvals', enforcement: 'roles-operator', detail: 'token approvals only to the position manager and router' },
    { rule: 'minWidthTicks', enforcement: 'custom-condition', detail: `range width ≥ ${m.minWidthTicks} ticks (mint and increase)` },
    { rule: 'maxWidthTicks', enforcement: 'custom-condition', detail: `range width ≤ ${m.maxWidthTicks} ticks` },
    {
      rule: 'maxCenterOffsetBps',
      enforcement: 'custom-condition',
      detail: `range centre within ${m.maxCenterOffsetBps} bps of its half-width from the ${m.twapWindow}s pool TWAP`,
    },
    {
      rule: 'minRebalanceInterval',
      enforcement: 'roles-allowance',
      detail: `one liquidity removal per ${m.minRebalanceInterval}s (call allowance, refill 1)`,
    },
    {
      rule: 'maxRebalancesPerEpoch',
      enforcement: 'roles-allowance',
      detail: `${m.maxRebalancesPerEpoch} new positions per ${m.epochLength}s epoch (call allowance)`,
    },
    { rule: 'maxMoveBps', enforcement: 'custom-condition', detail: `≤ ${m.maxMoveBps} bps of a position's liquidity removed per call` },
    {
      rule: 'maxMovePerEpochBps',
      enforcement: 'not-applicable',
      detail: 'cumulative share of liquidity needs vault state; bounded indirectly by the per-call cap × call allowances',
    },
    { rule: 'maxSwapBpsOfDepth', enforcement: 'custom-condition', detail: `swap input ≤ ${m.maxSwapBpsOfDepth} bps of in-range depth` },
    {
      rule: 'priceToleranceBps',
      enforcement: 'custom-condition',
      detail: `swap minimum output within ${m.priceToleranceBps} bps of the TWAP price after the pool fee`,
    },
    { rule: 'twapWindow', enforcement: 'custom-condition', detail: `reference = Uniswap v3 pool TWAP over ${m.twapWindow}s` },
    { rule: 'maxTvl', enforcement: 'roles-operator', detail: 'amount1Desired per mint ≤ maxTvl (token1 units)' },
    { rule: 'costAllowanceBps', enforcement: 'not-applicable', detail: 'needs the vault fee ledger' },
    { rule: 'impactThresholdBps', enforcement: 'not-applicable', detail: 'vault capacity rule' },
    { rule: 'typicalSwapBps', enforcement: 'not-applicable', detail: 'vault capacity rule' },
    { rule: 'safeWidthTicks', enforcement: 'not-applicable', detail: 'vault safety action' },
    { rule: 'deadmanEpochs', enforcement: 'not-applicable', detail: 'vault safety action' },
    { rule: 'maxDrawdownBps', enforcement: 'not-applicable', detail: 'alpha-ledger rule' },
    { rule: 'minBondBps', enforcement: 'not-applicable', detail: 'vault bond' },
    { rule: 'performanceFeeBps', enforcement: 'not-applicable', detail: 'vault fee' },
    { rule: 'epochLength', enforcement: 'roles-allowance', detail: 'allowance refill period for the per-epoch budget' },
    { rule: 'timelock', enforcement: 'not-applicable', detail: 'the Safe owners change the role; use a Delay modifier for a timelock' },
  ];
}

/** Safe Transaction Builder batch (Safe{Wallet} → Transaction Builder → load JSON). */
export function toSafeTransactionBuilder(policy: CompiledRolesPolicy, ctx: Pick<RolesCompileContext, 'chainId' | 'avatar' | 'roleName'>) {
  return {
    version: '1.0',
    chainId: String(ctx.chainId),
    createdAt: Date.now(),
    meta: {
      name: `Qorvex mandate → Zodiac Roles: ${ctx.roleName}`,
      description: 'Scopes the curator role to the Qorvex mandate on Uniswap v3.',
      txBuilderVersion: '1.16.5',
      createdFromSafeAddress: ctx.avatar,
    },
    transactions: policy.calls.map((c) => ({ to: c.to, value: c.value, data: c.data })),
  };
}

/** Zodiac Roles v2 ABI (re-exported from zodiac-roles-sdk). */
export { rolesAbi };
