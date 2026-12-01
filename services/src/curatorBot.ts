import type { Address, Hex, PublicClient, WalletClient } from 'viem';
import { alignTick, value, preflightIntent, randomNonce, readSlot0, readPoolLiquidity, readVaultState, signIntent, type Deployment, type PoolKey } from '@qorvex/sdk';
import type { IntentRelay } from './relay.js';
import { poolIdOf } from './market.js';

/**
 * Example automated curator strategy built on the SDK (PRD §8.2 "Automated strategies use the SDK"). It is the
 * curator's own process, not protocol infrastructure: it watches the price, and when the reference price leaves
 * the middle of the range it builds a re-centring intent, runs the same pre-flight checks the console shows,
 * signs with the curator key and posts it to the public relay. Submitters (Reactive, the keeper, anyone)
 * execute it; the vault re-verifies everything on-chain.
 */
export class CuratorBot {
  private lastPosted = 0;
  constructor(
    private readonly client: PublicClient,
    private readonly signer: WalletClient,
    private readonly d: Deployment,
    private readonly relay: IntentRelay,
    private readonly vault: Address,
    private readonly venueKey: PoolKey,
    private readonly halfWidthTicks = 300,
  ) {}

  async tick() {
    const s = await readVaultState(this.client, this.d, this.vault);
    if (s.curatorKey.toLowerCase() !== this.signer.account!.address.toLowerCase()) return;
    if (!s.consensus.ok) return;
    const now = Number((await this.client.getBlock()).timestamp);
    if (now - this.lastPosted < s.mandate.minRebalanceInterval) return;
    const ref = s.consensus.refTick;
    const width = s.tickUpper - s.tickLower;
    const centred = s.liquidity > 0n && width > 0 && Math.abs(2 * ref - (s.tickLower + s.tickUpper)) * 10_000 <= (s.mandate.maxCenterOffsetBps / 2) * width;
    // Deposits sit idle until the next rebalance: redeploy once idle exceeds 20% of the vault.
    const idleValue = value(s.idle0, s.idle1, s.consensus.refSqrtPriceX96);
    const idleHeavy = s.vaultValue > 0n && idleValue * 5n > s.vaultValue;
    if (centred && !idleHeavy) return;

    const spacing = s.poolKey.tickSpacing;
    const c = alignTick(ref, spacing);
    const half = alignTick(this.halfWidthTicks, spacing);
    // keep any move within the mandate's per-rebalance budget: shift at most half the current width
    const intent = {
      vault: this.vault,
      poolId: s.poolId,
      tickLower: c - half,
      tickUpper: c + half,
      maxSlippageBps: Math.min(30, s.mandate.priceToleranceBps),
      minFeeOutBps: 0,
      validAfter: BigInt(now),
      validUntil: BigInt(now + 900),
      nonce: randomNonce(),
    };
    if (s.liquidity > 0n) {
      const oldCentre = (s.tickLower + s.tickUpper) / 2;
      const maxShift = Math.floor(((s.tickUpper - s.tickLower) * s.mandate.maxMoveBps) / 10_000 / spacing) * spacing;
      const shift = Math.max(-maxShift, Math.min(maxShift, c - oldCentre));
      intent.tickLower = alignTick(oldCentre + shift - half, spacing);
      intent.tickUpper = intent.tickLower + 2 * half;
    }
    const venueId = poolIdOf(this.venueKey);
    const venue = await readSlot0(this.client, this.d.poolManager, venueId);
    const venueL = await readPoolLiquidity(this.client, this.d.poolManager, venueId);
    const pf = preflightIntent(intent, s, now, { liquidity: venueL, sqrtPriceX96: venue.sqrtPriceX96, fee: this.venueKey.fee });
    if (!pf.ok) {
      console.log('[curator-bot] preflight failed:', pf.checks.filter((x) => !x.pass).map((x) => x.rule).join(', '));
      return;
    }
    const signature = (await signIntent(this.signer, this.signer.account!, this.d.chainId, this.d.intentVerifier, intent)) as Hex;
    await this.relay.post({ intent: { ...intent, validAfter: intent.validAfter.toString(), validUntil: intent.validUntil.toString(), nonce: intent.nonce.toString() }, signature });
    this.lastPosted = now;
    console.log(`[curator-bot] posted intent ${intent.nonce} [${intent.tickLower}, ${intent.tickUpper}]`);
  }
}
