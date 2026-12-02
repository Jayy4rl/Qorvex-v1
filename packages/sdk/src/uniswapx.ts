/**
 * UniswapX ExclusiveDutchOrder construction and Permit2 witness signing (github.com/Uniswap/UniswapX,
 * src/lib/ExclusiveDutchOrderLib.sol). Used by the app (swappers) and the Qorvex filler service, which nets these
 * orders against due vault rebalances (QorvexFiller.fillNetted) or routes them through the Qorvex pool.
 */
import { encodeAbiParameters, hashTypedData, type Address, type Hex, type WalletClient, type Account } from 'viem';

export interface DutchOutput {
  token: Address;
  startAmount: bigint;
  endAmount: bigint;
  recipient: Address;
}

export interface ExclusiveDutchOrder {
  info: {
    reactor: Address;
    swapper: Address;
    nonce: bigint;
    deadline: bigint;
    additionalValidationContract: Address;
    additionalValidationData: Hex;
  };
  decayStartTime: bigint;
  decayEndTime: bigint;
  exclusiveFiller: Address;
  exclusivityOverrideBps: bigint;
  input: { token: Address; startAmount: bigint; endAmount: bigint };
  outputs: DutchOutput[];
}

const ZERO = '0x0000000000000000000000000000000000000000' as Address;

export const EXCLUSIVE_DUTCH_ORDER_WITNESS_TYPES = {
  PermitWitnessTransferFrom: [
    { name: 'permitted', type: 'TokenPermissions' },
    { name: 'spender', type: 'address' },
    { name: 'nonce', type: 'uint256' },
    { name: 'deadline', type: 'uint256' },
    { name: 'witness', type: 'ExclusiveDutchOrder' },
  ],
  TokenPermissions: [
    { name: 'token', type: 'address' },
    { name: 'amount', type: 'uint256' },
  ],
  ExclusiveDutchOrder: [
    { name: 'info', type: 'OrderInfo' },
    { name: 'decayStartTime', type: 'uint256' },
    { name: 'decayEndTime', type: 'uint256' },
    { name: 'exclusiveFiller', type: 'address' },
    { name: 'exclusivityOverrideBps', type: 'uint256' },
    { name: 'inputToken', type: 'address' },
    { name: 'inputStartAmount', type: 'uint256' },
    { name: 'inputEndAmount', type: 'uint256' },
    { name: 'outputs', type: 'DutchOutput[]' },
  ],
  OrderInfo: [
    { name: 'reactor', type: 'address' },
    { name: 'swapper', type: 'address' },
    { name: 'nonce', type: 'uint256' },
    { name: 'deadline', type: 'uint256' },
    { name: 'additionalValidationContract', type: 'address' },
    { name: 'additionalValidationData', type: 'bytes' },
  ],
  DutchOutput: [
    { name: 'token', type: 'address' },
    { name: 'startAmount', type: 'uint256' },
    { name: 'endAmount', type: 'uint256' },
    { name: 'recipient', type: 'address' },
  ],
} as const;

/** A swapper's exact-input order: sell `amountIn` of tokenIn for at least `minOut` of tokenOut, decaying from
 * `startOut` to `minOut` over the window. */
export function buildExactInOrder(p: {
  reactor: Address;
  swapper: Address;
  tokenIn: Address;
  tokenOut: Address;
  amountIn: bigint;
  startOut: bigint;
  minOut: bigint;
  nonce: bigint;
  now: bigint;
  decaySeconds?: bigint;
  deadlineSeconds?: bigint;
  exclusiveFiller?: Address;
}): ExclusiveDutchOrder {
  const decay = p.decaySeconds ?? 120n;
  return {
    info: {
      reactor: p.reactor,
      swapper: p.swapper,
      nonce: p.nonce,
      deadline: p.now + (p.deadlineSeconds ?? 600n),
      additionalValidationContract: ZERO,
      additionalValidationData: '0x',
    },
    decayStartTime: p.now,
    decayEndTime: p.now + decay,
    exclusiveFiller: p.exclusiveFiller ?? ZERO,
    exclusivityOverrideBps: 0n,
    input: { token: p.tokenIn, startAmount: p.amountIn, endAmount: p.amountIn },
    outputs: [{ token: p.tokenOut, startAmount: p.startOut, endAmount: p.minOut, recipient: p.swapper }],
  };
}

function witness(o: ExclusiveDutchOrder) {
  return {
    info: o.info,
    decayStartTime: o.decayStartTime,
    decayEndTime: o.decayEndTime,
    exclusiveFiller: o.exclusiveFiller,
    exclusivityOverrideBps: o.exclusivityOverrideBps,
    inputToken: o.input.token,
    inputStartAmount: o.input.startAmount,
    inputEndAmount: o.input.endAmount,
    outputs: o.outputs,
  };
}

function permitMessage(o: ExclusiveDutchOrder) {
  return {
    permitted: { token: o.input.token, amount: o.input.endAmount },
    spender: o.info.reactor,
    nonce: o.info.nonce,
    deadline: o.info.deadline,
    witness: witness(o),
  };
}

export function permit2Domain(chainId: number, permit2: Address) {
  return { name: 'Permit2', chainId, verifyingContract: permit2 } as const;
}

export function orderPermitDigest(chainId: number, permit2: Address, o: ExclusiveDutchOrder): Hex {
  return hashTypedData({
    domain: permit2Domain(chainId, permit2),
    types: EXCLUSIVE_DUTCH_ORDER_WITNESS_TYPES,
    primaryType: 'PermitWitnessTransferFrom',
    message: permitMessage(o) as any,
  });
}

export async function signExclusiveDutchOrder(
  wallet: WalletClient,
  account: Account | Address,
  chainId: number,
  permit2: Address,
  o: ExclusiveDutchOrder,
): Promise<Hex> {
  return wallet.signTypedData({
    account,
    domain: permit2Domain(chainId, permit2),
    types: EXCLUSIVE_DUTCH_ORDER_WITNESS_TYPES,
    primaryType: 'PermitWitnessTransferFrom',
    message: permitMessage(o) as any,
  });
}

/** abi.encode(ExclusiveDutchOrder) — the `order` bytes of a UniswapX SignedOrder. */
export function encodeExclusiveDutchOrder(o: ExclusiveDutchOrder): Hex {
  return encodeAbiParameters(
    [
      {
        type: 'tuple',
        components: [
          {
            name: 'info',
            type: 'tuple',
            components: [
              { name: 'reactor', type: 'address' },
              { name: 'swapper', type: 'address' },
              { name: 'nonce', type: 'uint256' },
              { name: 'deadline', type: 'uint256' },
              { name: 'additionalValidationContract', type: 'address' },
              { name: 'additionalValidationData', type: 'bytes' },
            ],
          },
          { name: 'decayStartTime', type: 'uint256' },
          { name: 'decayEndTime', type: 'uint256' },
          { name: 'exclusiveFiller', type: 'address' },
          { name: 'exclusivityOverrideBps', type: 'uint256' },
          {
            name: 'input',
            type: 'tuple',
            components: [
              { name: 'token', type: 'address' },
              { name: 'startAmount', type: 'uint256' },
              { name: 'endAmount', type: 'uint256' },
            ],
          },
          {
            name: 'outputs',
            type: 'tuple[]',
            components: [
              { name: 'token', type: 'address' },
              { name: 'startAmount', type: 'uint256' },
              { name: 'endAmount', type: 'uint256' },
              { name: 'recipient', type: 'address' },
            ],
          },
        ],
      },
    ],
    [o as any],
  );
}

/** Output owed by the decaying order at time `t` (linear decay, as DutchDecayLib). */
export function outputAt(o: ExclusiveDutchOrder, t: bigint, i = 0): bigint {
  const out = o.outputs[i];
  if (t <= o.decayStartTime) return out.startAmount;
  if (t >= o.decayEndTime) return out.endAmount;
  const elapsed = t - o.decayStartTime;
  const dur = o.decayEndTime - o.decayStartTime;
  return out.startAmount - ((out.startAmount - out.endAmount) * elapsed) / dur;
}

export function serializeOrder(o: ExclusiveDutchOrder) {
  return JSON.parse(JSON.stringify(o, (_, v) => (typeof v === 'bigint' ? v.toString() : v)));
}

export function deserializeOrder(j: any): ExclusiveDutchOrder {
  return {
    info: { ...j.info, nonce: BigInt(j.info.nonce), deadline: BigInt(j.info.deadline) },
    decayStartTime: BigInt(j.decayStartTime),
    decayEndTime: BigInt(j.decayEndTime),
    exclusiveFiller: j.exclusiveFiller,
    exclusivityOverrideBps: BigInt(j.exclusivityOverrideBps),
    input: { token: j.input.token, startAmount: BigInt(j.input.startAmount), endAmount: BigInt(j.input.endAmount) },
    outputs: j.outputs.map((x: any) => ({ ...x, startAmount: BigInt(x.startAmount), endAmount: BigInt(x.endAmount) })),
  };
}
