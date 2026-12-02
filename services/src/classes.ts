import type { Address, PublicClient, WalletClient } from 'viem';
import { HedgeModuleAbi, QorvexRegistryAbi, QorvexVaultAbi, TrancheManagerAbi, type Deployment } from '@qorvex/sdk';
import type { Monitor } from './monitor.js';

const ZERO = '0x0000000000000000000000000000000000000000';

export interface ClassModules {
  tranches?: Address; // classes 1-3
  hedge?: Address; // class 4
}

export async function classModules(client: PublicClient, d: Deployment, vault: Address): Promise<ClassModules> {
  const read = (c: number) =>
    client.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'classModuleOf', args: [vault, c] }) as Promise<Address>;
  const [senior, hedged] = await Promise.all([read(1), read(4)]);
  return { tranches: senior === ZERO ? undefined : senior, hedge: hedged === ZERO ? undefined : hedged };
}

/**
 * Share-class upkeep (permissionless calls; Reactive or anyone can make them too): roll tranche pools at each new
 * vault epoch (junior absorbs senior shortfall / earns its share of senior alpha) and keep the hedged class's
 * Panoptic short sized to its exposure.
 */
export class ClassKeeper {
  private lastHedge = new Map<string, number>();

  constructor(
    private readonly client: PublicClient,
    private readonly wallet: WalletClient,
    private readonly d: Deployment,
    private readonly monitor: Monitor,
    private readonly vaults: () => Address[],
    private readonly hedgeEverySec = 600,
  ) {}

  private async send(address: Address, abi: any, functionName: string) {
    const { request } = await this.client.simulateContract({ address, abi, functionName, args: [], account: this.wallet.account! } as any);
    const gas = ((await this.client.estimateContractGas(request as any)) * 13n) / 10n; // headroom for concurrent state changes
    const hash = await this.wallet.writeContract({ ...(request as any), gas });
    await this.client.waitForTransactionReceipt({ hash });
    return hash;
  }

  async tick(now: number) {
    if (!this.d.classFactory) return;
    for (const vault of this.vaults()) {
      const m = await classModules(this.client, this.d, vault).catch(() => ({}) as ClassModules);
      if (m.tranches) {
        const [epoch, last] = await Promise.all([
          this.client.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'epoch' }) as Promise<bigint>,
          this.client.readContract({ address: m.tranches, abi: TrancheManagerAbi, functionName: 'lastEpoch' }) as Promise<bigint>,
        ]);
        if (epoch > last) {
          const h = await this.send(m.tranches, TrancheManagerAbi, 'roll').catch((e) => console.error('[classes] roll', (e as Error).message.split('\n')[0]));
          if (h) console.log(`[classes] tranche roll ${vault} epoch ${epoch} ${h}`);
        }
      }
      if (m.hedge && now - (this.lastHedge.get(vault) ?? 0) >= this.hedgeEverySec) {
        this.lastHedge.set(vault, now);
        const supply = (await this.client.readContract({ address: m.hedge, abi: HedgeModuleAbi, functionName: 'poolShares' })) as bigint;
        if (supply === 0n) continue;
        try {
          const h = await this.send(m.hedge, HedgeModuleAbi, 'rehedge');
          const active = (await this.client.readContract({ address: m.hedge, abi: HedgeModuleAbi, functionName: 'hedgeActive' })) as boolean;
          if (!active) this.monitor.raise(vault, 'warning', 'hedge-unavailable', 'Panoptic hedge could not be opened: the hedged class is currently unhedged');
          console.log(`[classes] rehedge ${vault} ${h}`);
        } catch (e) {
          console.error('[classes] rehedge', (e as Error).message.split('\n')[0]);
        }
      }
    }
  }
}
