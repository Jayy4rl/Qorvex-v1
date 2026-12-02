import { encodeAbiParameters, keccak256, parseAbi, parseAbiParameters, type Address, type Hex, type PublicClient, type WalletClient } from 'viem';
import {
  LocalTokenAbi,
  PoolSwapTestAbi,
  buildExactInOrder,
  getSqrtPriceAtTick,
  readSlot0,
  readPoolLiquidity,
  serializeOrder,
  signExclusiveDutchOrder,
  type Deployment,
  type PoolKey,
} from '@qorvex/sdk';
import type { OrderBook } from './orders.js';

const V3_ROUTER_ABI = parseAbi([
  'function exactInputSingle((address tokenIn,address tokenOut,uint24 fee,address recipient,uint256 amountIn,uint256 amountOutMinimum,uint160 sqrtPriceLimitX96)) payable returns (uint256)',
]);
const V3_POOL_ABI = parseAbi(['function slot0() view returns (uint160,int24,uint16,uint16,uint16,uint8,bool)']);
const Q192 = 2n ** 192n;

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
    private readonly book?: OrderBook,
  ) {}

  async init() {
    const me = this.wallet.account!.address;
    for (const t of [this.d.token0, this.d.token1]) {
      await this.write(t, LocalTokenAbi, 'mint', [me, 10n ** 30n]);
      await this.write(t, LocalTokenAbi, 'approve', [this.d.swapRouter!, 2n ** 255n]);
      if (this.d.v3SwapRouter) await this.write(t, LocalTokenAbi, 'approve', [this.d.v3SwapRouter, 2n ** 255n]);
      await this.write(t, LocalTokenAbi, 'approve', [this.d.permit2, 2n ** 255n]); // UniswapX orders pull via Permit2
    }
  }

  /** Arbitrage the Uniswap v3 pool (Panoptic's and the Zodiac condition's TWAP source) to the venue price. */
  private async arbV3(targetTick: number) {
    if (!this.d.v3SwapRouter || !this.d.v3Pool) return;
    const [, tick] = (await this.client.readContract({ address: this.d.v3Pool, abi: V3_POOL_ABI, functionName: 'slot0' })) as any;
    if (Math.abs(targetTick - Number(tick)) < 2) return;
    const zeroForOne = targetTick < Number(tick);
    await this.write(this.d.v3SwapRouter, V3_ROUTER_ABI, 'exactInputSingle', [
      {
        tokenIn: zeroForOne ? this.d.token0 : this.d.token1,
        tokenOut: zeroForOne ? this.d.token1 : this.d.token0,
        fee: 500,
        recipient: this.wallet.account!.address,
        amountIn: 10n ** 30n,
        amountOutMinimum: 0n,
        sqrtPriceLimitX96: getSqrtPriceAtTick(targetTick),
      },
    ]);
  }

  /** A retail swapper posts a small UniswapX order around the venue price (netted or filled by the Qorvex filler). */
  private async postOrder() {
    if (!this.book || !this.d.uniswapXReactor) return;
    const { sqrtPriceX96 } = await readSlot0(this.client, this.d.poolManager, poolIdOf(this.venueKey));
    const p2 = sqrtPriceX96 * sqrtPriceX96;
    const zeroForOne = Math.random() < 0.5;
    const wethIn = this.d.wethIsToken0 === zeroForOne;
    const amountIn = wethIn ? 5n * 10n ** 17n : 1_500n * 10n ** 6n;
    const fair = zeroForOne ? (amountIn * p2) / Q192 : (amountIn * Q192) / p2;
    const me = this.wallet.account!.address;
    const now = BigInt((await this.client.getBlock()).timestamp);
    const order = buildExactInOrder({
      reactor: this.d.uniswapXReactor,
      swapper: me,
      tokenIn: zeroForOne ? this.d.token0 : this.d.token1,
      tokenOut: zeroForOne ? this.d.token1 : this.d.token0,
      amountIn,
      startOut: (fair * 9_990n) / 10_000n,
      minOut: (fair * 9_900n) / 10_000n,
      nonce: BigInt(keccak256(encodeAbiParameters(parseAbiParameters('uint256, uint256'), [now, BigInt(this.step)]))) >> 8n,
      now,
      decaySeconds: 300n,
      deadlineSeconds: 1_800n,
    });
    const signature = await signExclusiveDutchOrder(this.wallet, this.wallet.account!, this.d.chainId, this.d.permit2, order);
    await this.book.post({ order: serializeOrder(order), signature });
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
    await this.arbV3(target).catch((e) => console.error('[market] v3', (e as Error).message.split('\n')[0]));
    if (this.step % 5 === 0) await this.postOrder().catch((e) => console.error('[market] order', (e as Error).message.split('\n')[0]));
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
