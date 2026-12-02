import { hashTypedData, type Address, type Hex, type WalletClient, type Account } from 'viem';
import type { RebalanceIntent } from './types.js';

/** EIP-712 domain of the IntentVerifier (name "Qorvex", version "1"). */
export function intentDomain(chainId: number, verifyingContract: Address) {
  return { name: 'Qorvex', version: '1', chainId, verifyingContract } as const;
}

export const INTENT_TYPES = {
  RebalanceIntent: [
    { name: 'vault', type: 'address' },
    { name: 'poolId', type: 'bytes32' },
    { name: 'tickLower', type: 'int24' },
    { name: 'tickUpper', type: 'int24' },
    { name: 'maxSlippageBps', type: 'uint16' },
    { name: 'minFeeOutBps', type: 'uint16' },
    { name: 'validAfter', type: 'uint64' },
    { name: 'validUntil', type: 'uint64' },
    { name: 'nonce', type: 'uint256' },
  ],
} as const;

export function intentDigest(chainId: number, verifier: Address, intent: RebalanceIntent): Hex {
  return hashTypedData({ domain: intentDomain(chainId, verifier), types: INTENT_TYPES, primaryType: 'RebalanceIntent', message: intent });
}

/**
 * Sign a rebalance intent. Works with any viem wallet: a hardware wallet, a browser wallet, a local key or an
 * HSM-backed account. For ERC-1271 curators (Safe), sign with an owner key and pass the Safe's expected format.
 */
export async function signIntent(
  wallet: WalletClient,
  account: Account | Address,
  chainId: number,
  verifier: Address,
  intent: RebalanceIntent,
): Promise<Hex> {
  return wallet.signTypedData({
    account,
    domain: intentDomain(chainId, verifier),
    types: INTENT_TYPES,
    primaryType: 'RebalanceIntent',
    message: intent,
  });
}

/** Random 64-bit nonce: nonces are unordered (bitmap per vault), so collisions only need to be improbable. */
export function randomNonce(): bigint {
  const b = new Uint8Array(8);
  globalThis.crypto.getRandomValues(b);
  return b.reduce((acc, x) => (acc << 8n) | BigInt(x), 0n);
}

/** JSON-safe encoding for the relay API. */
export function serializeIntent(i: RebalanceIntent) {
  return { ...i, validAfter: i.validAfter.toString(), validUntil: i.validUntil.toString(), nonce: i.nonce.toString() };
}

export function deserializeIntent(j: any): RebalanceIntent {
  return {
    vault: j.vault,
    poolId: j.poolId,
    tickLower: Number(j.tickLower),
    tickUpper: Number(j.tickUpper),
    maxSlippageBps: Number(j.maxSlippageBps),
    minFeeOutBps: Number(j.minFeeOutBps ?? 0),
    validAfter: BigInt(j.validAfter),
    validUntil: BigInt(j.validUntil),
    nonce: BigInt(j.nonce),
  };
}

/** Submitter tip authorization (IntentVerifier.TIP_TYPEHASH): the curator key pays `tipShares` from tip escrow. */
export const TIP_TYPES = {
  TipAuthorization: [
    { name: 'intentDigest', type: 'bytes32' },
    { name: 'tipShares', type: 'uint256' },
  ],
} as const;

export function tipDigest(chainId: number, verifier: Address, intent: RebalanceIntent, tipShares: bigint): Hex {
  return hashTypedData({
    domain: intentDomain(chainId, verifier),
    types: TIP_TYPES,
    primaryType: 'TipAuthorization',
    message: { intentDigest: intentDigest(chainId, verifier, intent), tipShares },
  });
}

export async function signTip(
  wallet: WalletClient,
  account: Account | Address,
  chainId: number,
  verifier: Address,
  intent: RebalanceIntent,
  tipShares: bigint,
): Promise<Hex> {
  return wallet.signTypedData({
    account,
    domain: intentDomain(chainId, verifier),
    types: TIP_TYPES,
    primaryType: 'TipAuthorization',
    message: { intentDigest: intentDigest(chainId, verifier, intent), tipShares },
  });
}
