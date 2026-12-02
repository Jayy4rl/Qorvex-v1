import type { Address, PublicClient } from 'viem';
import { CONSENSUS_REASONS, PriceGuardAbi, QorvexRegistryAbi, QorvexVaultAbi, type Deployment } from '@qorvex/sdk';
import type { Db } from './db.js';
import type { IndexedEvent } from './indexer.js';

export type Severity = 'info' | 'warning' | 'critical';

/**
 * Monitoring for sentinels and the protocol team (PRD §5 "Monitoring", §8.4): rejected-intent spikes,
 * price-guard failures, exit queue depth, curator freezes, queued mandate changes and tier changes.
 * Alerts are stored, served by the API and optionally POSTed to a webhook (Slack/Discord/PagerDuty-compatible).
 */
export class Monitor {
  private lastState = new Map<string, string>();

  constructor(private readonly db: Db, private readonly webhook?: string) {}

  raise(vault: string | undefined, severity: Severity, kind: string, message: string) {
    const key = `${vault}:${kind}:${message}`;
    if (this.lastState.get(`${vault}:${kind}`) === key && kind !== 'intent-rejected') return; // dedupe repeats
    this.lastState.set(`${vault}:${kind}`, key);
    const ts = Math.floor(Date.now() / 1000);
    this.db.prepare('INSERT INTO alerts (ts, vault, severity, kind, message) VALUES (?, ?, ?, ?, ?)').run(ts, vault?.toLowerCase() ?? null, severity, kind, message);
    console.log(`[alert:${severity}] ${kind} ${vault ?? ''} ${message}`);
    if (this.webhook) {
      fetch(this.webhook, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ text: `[Qorvex ${severity}] ${kind} ${vault ?? ''}: ${message}` }),
      }).catch(() => {});
    }
  }

  clear(vault: string, kind: string) {
    this.lastState.delete(`${vault}:${kind}`);
  }

  /** Event-driven alerts. */
  onEvent(e: IndexedEvent) {
    const a = e.args as any;
    switch (e.name) {
      case 'IntentRejected': {
        this.raise(e.address, 'warning', 'intent-rejected', `Intent ${a.nonce} rejected (${a.reason})`);
        const hourAgo = e.ts - 3600;
        const n = (this.db.prepare("SELECT COUNT(*) AS n FROM events WHERE address = ? AND name = 'IntentRejected' AND ts >= ?").get(e.address, hourAgo) as any).n;
        if (n >= 3) this.raise(e.address, 'critical', 'rejection-spike', `${n} rejected intents in the last hour: possible attack or bad curator`);
        break;
      }
      case 'CuratorFrozen':
        this.raise(e.address, 'critical', 'curator-frozen', `Curator frozen until ${a.until}`);
        break;
      case 'Derisked':
        this.raise(e.address, 'critical', 'derisked', `Sentinel pulled ${a.liquidityRemoved} liquidity to idle`);
        break;
      case 'ChangeQueued':
        this.raise(a.vault, 'warning', 'mandate-change', `Change #${a.id} queued, executable at ${a.eta}: depositors may exit meanwhile`);
        break;
      case 'TierChanged':
        this.raise(undefined, 'info', 'tier-change', `Curator ${a.curator} tier ${a.fromTier} → ${a.toTier}`);
        break;
      case 'BondSlashed':
        this.raise(e.address, 'critical', 'bond-slashed', `${a.shares} bond shares slashed to depositors`);
        break;
      case 'Objected':
        this.raise(undefined, 'info', 'depositor-objection', `Depositors object to change #${a.changeId}: ${a.total} shares locked`);
        break;
      case 'ChangeBlockedByDepositors':
        this.raise(a.vault, 'critical', 'change-blocked', `Change #${a.id} blocked by depositor vote`);
        break;
      case 'HedgeUnavailable':
        this.raise(undefined, 'warning', 'hedge-unavailable', `Hedged class could not reach Panoptic (${e.address}): class is unhedged until the next rehedge`);
        break;
      case 'Imported':
        this.raise(undefined, 'info', 'record-imported', `Brevis-proven record imported for ${a.curator}: ${a.epochs} epochs`);
        break;
      case 'WithdrawQueued':
        this.raise(e.address, 'info', 'exit-queued', `Exit request ${a.requestId} queued (${a.shares} shares)`);
        break;
    }
  }

  /** Periodic state checks per vault. */
  async poll(client: PublicClient, d: Deployment, vaults: Address[]) {
    for (const v of vaults) {
      try {
        const [key, m, pS, pJ, supply] = await Promise.all([
          client.readContract({ address: v, abi: QorvexVaultAbi, functionName: 'poolKey' }) as Promise<any>,
          client.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'mandateOf', args: [v] }) as Promise<any>,
          client.readContract({ address: v, abi: QorvexVaultAbi, functionName: 'pendingSeniorShares' }) as Promise<bigint>,
          client.readContract({ address: v, abi: QorvexVaultAbi, functionName: 'pendingJuniorShares' }) as Promise<bigint>,
          client.readContract({ address: v, abi: QorvexVaultAbi, functionName: 'totalSupply' }) as Promise<bigint>,
        ]);
        const c = (await client.readContract({ address: d.priceGuard, abi: PriceGuardAbi, functionName: 'consensus', args: [key, m.priceToleranceBps, m.twapWindow] })) as any;
        if (!c.ok) this.raise(v, 'warning', 'price-guard', `Price guard failing: ${CONSENSUS_REASONS[Number(c.reason)]}`);
        else this.clear(v.toLowerCase(), 'price-guard');
        const queued = pS + pJ;
        if (supply > 0n && queued * 100n > supply * 5n) this.raise(v, 'warning', 'exit-queue', `Exit queue holds ${(Number((queued * 10000n) / supply) / 100).toFixed(2)}% of supply`);
      } catch (e) {
        console.error('[monitor]', (e as Error).message.split('\n')[0]);
      }
    }
  }

  list(vault?: string, limit = 200) {
    return vault
      ? (this.db.prepare('SELECT * FROM alerts WHERE vault = ? ORDER BY id DESC LIMIT ?').all(vault.toLowerCase(), limit) as any[])
      : (this.db.prepare('SELECT * FROM alerts ORDER BY id DESC LIMIT ?').all(limit) as any[]);
  }
}
