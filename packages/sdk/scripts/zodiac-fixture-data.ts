/** Fixed inputs shared by the Zodiac fixture generator and its tests (no side effects). */
import type { Mandate } from '../src/types.js';

export const FIXTURE_ADDRESSES = {
  token0: '0x00000000000000000000000000000000000E1000',
  token1: '0x00000000000000000000000000000000000E2000',
  factory: '0x00000000000000000000000000000000000E3000',
  positionManager: '0x00000000000000000000000000000000000E4000',
  swapRouter: '0x00000000000000000000000000000000000E5000',
  condition: '0x00000000000000000000000000000000000E6000',
  roles: '0x00000000000000000000000000000000000E7000',
  avatar: '0x00000000000000000000000000000000000E8000',
  member: '0x00000000000000000000000000000000000E9000',
} as const;

export const FIXTURE_MANDATE: Mandate = {
  minWidthTicks: 200,
  maxWidthTicks: 4000,
  maxCenterOffsetBps: 2000,
  minRebalanceInterval: 600,
  maxRebalancesPerEpoch: 3,
  maxMoveBps: 5000,
  maxMovePerEpochBps: 20000,
  maxSwapBpsOfDepth: 200,
  priceToleranceBps: 100,
  twapWindow: 600,
  costAllowanceBps: 30,
  maxTvl: 1_000_000_000_000n,
  impactThresholdBps: 50,
  typicalSwapBps: 500,
  safeWidthTicks: 6000,
  deadmanEpochs: 3,
  maxDrawdownBps: 1500,
  minBondBps: 200,
  performanceFeeBps: 1500,
  epochLength: 86400,
  timelock: 172800,
};
