import type { Address, Hex } from 'viem';

/** Mirror of the on-chain `Mandate` struct (contracts/src/libraries/Types.sol), field order preserved. */
export interface Mandate {
  minWidthTicks: number;
  maxWidthTicks: number;
  maxCenterOffsetBps: number;
  minRebalanceInterval: number;
  maxRebalancesPerEpoch: number;
  maxMoveBps: number;
  maxMovePerEpochBps: number;
  maxSwapBpsOfDepth: number;
  priceToleranceBps: number;
  twapWindow: number;
  costAllowanceBps: number;
  maxTvl: bigint;
  impactThresholdBps: number;
  typicalSwapBps: number;
  safeWidthTicks: number;
  deadmanEpochs: number;
  maxDrawdownBps: number;
  minBondBps: number;
  performanceFeeBps: number;
  epochLength: number;
  timelock: number;
}

/** Mirror of the on-chain `RebalanceIntent` struct signed with EIP-712. */
export interface RebalanceIntent {
  vault: Address;
  poolId: Hex;
  tickLower: number;
  tickUpper: number;
  maxSlippageBps: number;
  minFeeOutBps: number;
  validAfter: bigint;
  validUntil: bigint;
  nonce: bigint;
}

export interface SignedIntent {
  intent: RebalanceIntent;
  signature: Hex;
}

export interface PoolKey {
  currency0: Address;
  currency1: Address;
  fee: number;
  tickSpacing: number;
  hooks: Address;
}

export interface Deployment {
  chainId: number;
  poolManager: Address;
  permit2: Address;
  eas: Address;
  schemaRegistry: Address;
  dataStreamsVerifierProxy: Address;
  dataStreamsVerifier?: Address;
  feedId: Hex;
  weth: Address;
  usdc: Address;
  token0: Address;
  token1: Address;
  config: Address;
  registry: Address;
  passport: Address;
  passportSchema: Hex;
  factory: Address;
  hook: Address;
  priceGuard: Address;
  intentVerifier: Address;
  intentBoard: Address;
  sentinelModule: Address;
  swapRouter?: Address;
  positionManager?: Address;
  v3PositionManager?: Address;
  migrationRouter?: Address;
  morphoVault?: Address;
  morphoAdapter?: Address;
  demoVault?: Address;
  vaultFlows?: Address;
  // v3 / periphery
  v3Factory?: Address;
  v3SwapRouter?: Address;
  v3Pool?: Address;
  // release 3
  uniswapXReactor?: Address;
  filler?: Address;
  mandateVoting?: Address;
  classFactory?: Address;
  verifiedGate?: Address;
  coinbaseIndexer?: Address;
  coinbaseSchema?: Hex;
  coinbaseAttester?: Address;
  opEasPredeploy?: Address;
  panopticPool?: Address;
  panopticSfpm?: Address;
  trancheManager?: Address;
  hedgeModule?: Address;
  // release 4
  brevisRequest?: Address;
  trackRecordImporter?: Address;
  backtestVerifier?: Address;
  vkTrackRecord?: Hex;
  vkBacktest?: Hex;
  legacyPassport?: Address;
  morphoBlue?: Address;
  collateralOracle?: Address;
  curatorSafe?: Address;
  zodiacRoles?: Address;
  mandateRolesCondition?: Address;
  // liquidity managers (migration sources)
  gammaHypervisor?: Address;
  arrakisVault?: Address;
  poolFee: number;
  tickSpacing: number;
  wethIsToken0: boolean;
  /** Block the deployment started at (indexers start here on public chains). */
  startBlock?: number;
  /** Testnets: "self" = operator-held oracle set; "chainlink" = Chainlink's VerifierProxy. */
  oracleMode?: 'self' | 'chainlink';
  arrakisFactory?: Address;
}

/** Snapshot of a vault's on-chain state used by the apps and the preflight checker. */
export interface VaultState {
  address: Address;
  name: string;
  poolKey: PoolKey;
  poolId: Hex;
  totalSupply: bigint;
  idle0: bigint;
  idle1: bigint;
  reserved0: bigint;
  reserved1: bigint;
  liquidity: bigint;
  tickLower: number;
  tickUpper: number;
  basket0: bigint;
  basket1: bigint;
  highWaterMark: bigint;
  peakAlpha: bigint;
  epoch: bigint;
  epochStart: bigint;
  lastRebalanceAt: bigint;
  lastCuratorEpoch: bigint;
  frozenUntil: bigint;
  rebalancesThisEpoch: number;
  rejectionsThisEpoch: number;
  movedBpsThisEpoch: number;
  bondShares: bigint;
  capacityCap: bigint;
  pendingSeniorShares: bigint;
  pendingJuniorShares: bigint;
  mandate: Mandate;
  curator: Address;
  curatorKey: Address;
  sentinel: Address;
  spotTick: number;
  sqrtPriceX96: bigint;
  consensus: PriceConsensus;
  vaultValue: bigint; // token1 units at the reference (or spot) price
  basketValue: bigint;
  alphaIndex: bigint; // 1e18
  tier: number;
}

export interface PriceConsensus {
  ok: boolean;
  reason: number;
  spotTick: number;
  twapTick: number;
  oracleTick: number;
  refTick: number;
  refSqrtPriceX96: bigint;
}

export const CONSENSUS_REASONS: Record<number, string> = {
  0: 'Prices agree',
  1: 'No oracle feed configured',
  2: 'Oracle report stale',
  3: 'TWAP unavailable',
  4: 'Spot disagrees with TWAP',
  5: 'Spot disagrees with Chainlink',
  6: 'TWAP disagrees with Chainlink',
};
