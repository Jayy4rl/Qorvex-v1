import { encodeAbiParameters, keccak256, parseAbiParameters, type Address, type Hex, type PublicClient, type WalletClient } from 'viem';
import { LocalTokenAbi, PoolSwapTestAbi, getSqrtPriceAtTick, readSlot0, readPoolLiquidity, type Deployment, type PoolKey } from '@qorvex/sdk';

export function poolIdOf(k: PoolKey): Hex {
  return keccak256(
    encodeAbiParameters(parseAbiParameters('address, address, uint24, int24, address'), [k.currency0, k.currency1, k.fee, k.tickSpacing, k.hooks]),
  );
}

/**
 * LOCAL CHAINS ONLY. A market simulator so the demo has a living market: the "canonical" venue price follows a
 * random walk (traders swap on the deep vanilla pool), and arbitrageurs align the Qorvex pool with it, paying
 * swap fees to vault positions. Uses the public v4 PoolSwapTest router and the faucet tokens.
 */
export class MarketSimulator {
  private step = 0;
  constructor(
    private readonly client: PublicClient,
    private readonly wallet: WalletClient,
    private readonly d: Deployment,
    private readonly qorvexKey: PoolKey,
    private readonly venueKey: PoolKey,
    private readonly volatilityTicks = 25,
  ) {}

  async init() {
    const me = this.wallet.account!.address;
    for (const t of [this.d.token0, this.d.token1]) {
      await this.write(t, LocalTokenAbi, 'mint', [me, 10n ** 30n]);
      await this.write(t, LocalTokenAbi, 'approve', [this.d.swapRouter!, 2n ** 255n]);
    }
  }

  private async write(address: Address, abi: any, functionName: string, args: any[]) {
    const hash = await this.wallet.writeContract({ address, abi, functionName, args, chain: this.wallet.chain, account: this.wallet.account! } as any);
    return this.client.waitForTransactionReceipt({ hash });
  }

  private async swapTo(key: PoolKey, targetTick: number) {
    const { tick } = await readSlot0(this.client, this.d.poolManager, poolIdOf(key));
    if (Math.abs(targetTick - tick) < 1) return;
    const zeroForOne = targetTick < tick;
    await this.write(this.d.swapRouter!, PoolSwapTestAbi, 'swap', [
      key,
      { zeroForOne, amountSpecified: -(10n ** 30n), sqrtPriceLimitX96: getSqrtPriceAtTick(targetTick) },
      { takeClaims: false, settleUsingBurn: false },
      '0x',
    ]);
  }

  /** One market step: venue random walk, then arbitrage the Qorvex pool to the venue price (with round-trip noise). */
  async tick() {
    this.step++;
    const venue = await readSlot0(this.client, this.d.poolManager, poolIdOf(this.venueKey));
    const drift = Math.round((Math.random() - 0.5) * 2 * this.volatilityTicks);
    await this.swapTo(this.venueKey, venue.tick + drift);
    const target = (await readSlot0(this.client, this.d.poolManager, poolIdOf(this.venueKey))).tick;
    const q = await readSlot0(this.client, this.d.poolManager, poolIdOf(this.qorvexKey));
    if (q.sqrtPriceX96 === 0n) return;
    // Never push an empty pool around: with no in-range liquidity there is nobody to trade with.
    if ((await readPoolLiquidity(this.client, this.d.poolManager, poolIdOf(this.qorvexKey))) === 0n) return;
    // Retail flow overshoots then arbitrage pulls it back: both legs pay LP fees to the vaults.
    const overshoot = Math.round((Math.random() - 0.5) * 30);
    try {
      await this.swapTo(this.qorvexKey, target + overshoot);
      await this.swapTo(this.qorvexKey, target);
    } catch (e) {
      // e.g. no in-range liquidity: nothing to trade against
    }
  }
}
