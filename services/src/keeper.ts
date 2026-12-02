import { tipEscrow, type Filler } from './orders.js';
import { BaseError, ContractFunctionRevertedError, type Address, type Hex, type PublicClient, type WalletClient } from 'viem';
import { PriceGuardAbi, QorvexVaultAbi, QorvexRegistryAbi, readSlot0, type Deployment } from '@qorvex/sdk';
import type { ReportSource } from '@qorvex/sdk/node';
import type { IntentRelay } from './relay.js';
import type { Monitor } from './monitor.js';

/** Mandate-violation errors: an intent failing one of these is recorded on-chain as a rejection. */
export const MANDATE_ERRORS = new Set([
  'RangeWidth', 'RangeMisaligned', 'RangeOffCentre', 'TooFrequent', 'EpochRebalanceLimit', 'SlippageAboveMandate',
  'MoveTooLarge', 'EpochMoveLimit', 'CostCapExceeded', 'SwapPriceTooLow',
]);

export function revertName(e: unknown): { name?: string; args?: readonly unknown[] } {
  if (e instanceof BaseError) {
    const r = e.walk((x) => x instanceof ContractFunctionRevertedError) as ContractFunctionRevertedError | null;
    if (r?.data) return { name: r.data.errorName, args: r.data.args };
    return { name: r?.reason ?? undefined };
  }
  return {};
}

/**
 * Permissionless keeper / submitter (PRD §3 "Submitter", §9 Reactive fallback). Everything it does anyone can
 * do: push verified Data Streams reports, submit due signed intents, run epoch checkpoints, process the exit
 * queue. It never holds funds and cannot change what a curator signed.
 */
export class Keeper {
  private lastPush = 0;

  constructor(
    private readonly client: PublicClient,
    private readonly wallet: WalletClient,
    private readonly d: Deployment,
    private readonly relay: IntentRelay,
    private readonly monitor: Monitor,
    private readonly vaults: () => Address[],
    private readonly reports?: ReportSource,
    private readonly pushEverySec = 30,
    private readonly filler?: Filler,
  ) {}

  private async send(address: Address, abi: any, functionName: string, args: any[] = []) {
    const { request } = await this.client.simulateContract({ address, abi, functionName, args, account: this.wallet.account! });
    const gas = ((await this.client.estimateContractGas(request as any)) * 13n) / 10n; // headroom for concurrent state changes
    const hash = await this.wallet.writeContract({ ...(request as any), gas });
    const rcpt = await this.client.waitForTransactionReceipt({ hash });
    return { hash, status: rcpt.status };
  }

  async tick() {
    const block = await this.client.getBlock();
    const now = Number(block.timestamp);
    await this.pushPrice(now).catch((e) => this.monitor.raise(undefined, 'warning', 'price-push', `Data Streams push failed: ${(e as Error).message}`));
    for (const vault of this.vaults()) {
      await this.serviceVault(vault, now).catch((e) => console.error('[keeper]', vault, (e as Error).message.split('\n')[0]));
    }
    await this.submitIntents(now);
  }

  async pushPrice(now: number, force = false) {
    if (!this.reports) return;
    if (!force && now - this.lastPush < this.pushEverySec) return;
    const r = await this.reports.latest(this.d.feedId);
    await this.send(this.d.priceGuard, PriceGuardAbi, 'submitReport', [r.fullReport]);
    this.lastPush = now;
  }

  private async serviceVault(vault: Address, now: number) {
    const [epochStart, pendingS, pendingJ, mandate] = await Promise.all([
      this.client.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'epochStart' }) as Promise<bigint>,
      this.client.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'pendingSeniorShares' }) as Promise<bigint>,
      this.client.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'pendingJuniorShares' }) as Promise<bigint>,
      this.client.readContract({ address: this.d.registry, abi: QorvexRegistryAbi, functionName: 'mandateOf', args: [vault] }) as Promise<any>,
    ]);
    if (now >= Number(epochStart) + Number(mandate.epochLength)) {
      const r = await this.send(vault, QorvexVaultAbi, 'checkpoint');
      console.log(`[keeper] checkpoint ${vault} ${r.hash}`);
    }
    if (pendingS + pendingJ > 0n) {
      const ok = (await this.client.simulateContract({ address: vault, abi: QorvexVaultAbi, functionName: 'processQueue', account: this.wallet.account! })).result;
      if (ok) {
        const r = await this.send(vault, QorvexVaultAbi, 'processQueue');
        console.log(`[keeper] processQueue ${vault} ${r.hash}`);
      }
    }
  }

  async submitIntents(now: number) {
    for (const { digest, intent, signature, tip, tipSignature } of this.relay.due(now)) {
      if (Number(intent.validUntil) < now) {
        this.relay.mark(digest, 'expired');
        continue;
      }
      try {
        // 1) cross the rebalance swap against an open UniswapX order (netting), else 2) execute it directly,
        // claiming the curator's submitter tip when one was signed and the escrow can pay it
        const netted = this.filler ? await this.filler.tryNet(intent, signature, tip, tipSignature, now) : undefined;
        if (netted) {
          this.relay.mark(digest, 'executed', 'netted against a UniswapX order', netted);
          console.log(`[keeper] executed intent ${intent.nonce} on ${intent.vault} netted (${netted})`);
          continue;
        }
        const payTip = tip > 0n && (await tipEscrow(this.client, intent.vault)) > 0n;
        const r = payTip
          ? await this.send(intent.vault, QorvexVaultAbi, 'executeIntentWithOptions', [intent, signature, 0n, tip, tipSignature])
          : await this.send(intent.vault, QorvexVaultAbi, 'executeIntent', [intent, signature]);
        this.relay.mark(digest, r.status === 'success' ? 'executed' : 'failed', payTip ? `submitter tip ${tip}` : undefined, r.hash);
        console.log(`[keeper] executed intent ${intent.nonce} on ${intent.vault}${payTip ? ' (tip claimed)' : ''}`);
      } catch (e) {
        const { name, args } = revertName(e);
        if (name && MANDATE_ERRORS.has(name)) {
          // Record the curator-signed violation on-chain (burns the nonce, counts against the passport).
          try {
            const r = await this.send(intent.vault, QorvexVaultAbi, 'reportRejectedIntent', [intent, signature]);
            this.relay.mark(digest, 'rejected', name, r.hash);
          } catch (e2) {
            this.relay.mark(digest, 'rejected', name);
          }
          this.monitor.raise(intent.vault, 'warning', 'intent-rejected', `Intent ${intent.nonce} violates the mandate: ${name}`);
        } else if (name === 'IntentInvalid') {
          const status = Number(args?.[0]);
          const label = ['valid', 'bad-signature', 'nonce-used', 'not-yet-valid', 'expired'][status] ?? 'invalid';
          if (label === 'nonce-used') this.relay.mark(digest, 'executed', 'executed by another submitter');
          else if (label !== 'not-yet-valid') this.relay.mark(digest, label);
        } else if (name === 'PriceDisagreement') {
          this.relay.mark(digest, 'pending', `waiting for price consensus (reason ${args?.[0]})`);
        } else {
          this.relay.mark(digest, 'pending', name ?? (e as Error).message.split('\n')[0]);
        }
      }
    }
  }
}

/** Local-chain price source: the canonical market price taken from the deep vanilla v4 swap venue. */
export function venuePriceSource(client: PublicClient, d: Deployment, venuePoolId: Hex) {
  return async () => {
    const { sqrtPriceX96 } = await readSlot0(client, d.poolManager, venuePoolId);
    const q96 = 1n << 96n;
    // ETH/USD with 18 decimals; WETH has 18 decimals, USDC 6.
    return d.wethIsToken0
      ? (((sqrtPriceX96 * sqrtPriceX96) / q96) * 10n ** 30n) / q96
      : (((10n ** 30n * q96) / sqrtPriceX96) * q96) / sqrtPriceX96;
  };
}
