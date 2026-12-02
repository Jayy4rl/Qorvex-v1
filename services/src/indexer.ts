import { decodeEventLog, parseAbiItem, type Abi, type Address, type Hex, type Log, type PublicClient } from 'viem';
import {
  QorvexVaultAbi,
  VaultFactoryAbi,
  QorvexRegistryAbi,
  PassportAttesterAbi,
  PriceGuardAbi,
  IntentBoardAbi,
  MandateVotingAbi,
  TrackRecordImporterAbi,
  BacktestVerifierAbi,
  QorvexFillerAbi,
  TrancheManagerAbi,
  HedgeModuleAbi,
  type Deployment,
} from '@qorvex/sdk';
import { getMeta, setMeta, toJson, type Db } from './db.js';

const SWAP_EVENT = parseAbiItem(
  'event Swap(bytes32 indexed id, address indexed sender, int128 amount0, int128 amount1, uint160 sqrtPriceX96, uint128 liquidity, int24 tick, uint24 fee)',
);

type Listener = (e: IndexedEvent) => void;

export interface IndexedEvent {
  id: string;
  block: number;
  ts: number;
  tx: Hex;
  logIndex: number;
  address: Address;
  name: string;
  args: Record<string, unknown>;
}

/**
 * Indexes vault, ledger, intent and passport events (PRD §5 "Indexer and analytics") plus Qorvex pool swaps
 * (price history for mandate backtests). Polls `eth_getLogs` in bounded ranges and persists to SQLite.
 */
export class Indexer {
  private vaults = new Set<string>();
  private classModules = new Map<string, 'tranches' | 'hedge'>();
  private poolIds = new Set<string>();
  private blockTs = new Map<bigint, number>();
  private listeners: Listener[] = [];
  private running = false;

  constructor(private readonly client: PublicClient, private readonly db: Db, private readonly d: Deployment, private readonly batch = 2_000n) {
    for (const row of db.prepare('SELECT address, pool_id FROM vaults').all() as any[]) {
      this.vaults.add(row.address.toLowerCase());
      this.poolIds.add(row.pool_id);
    }
    for (const row of db.prepare("SELECT args FROM events WHERE name = 'ClassModuleSet'").all() as any[]) {
      const a = JSON.parse(row.args);
      this.classModules.set(String(a.module).toLowerCase(), Number(a.class_) === 4 ? 'hedge' : 'tranches');
    }
  }

  onEvent(l: Listener) {
    this.listeners.push(l);
  }

  vaultList(): Address[] {
    return [...this.vaults] as Address[];
  }

  private abiFor(address: string): Abi | undefined {
    const a = address.toLowerCase();
    if (this.vaults.has(a)) return QorvexVaultAbi as Abi;
    if (a === this.d.factory.toLowerCase()) return VaultFactoryAbi as Abi;
    if (a === this.d.registry.toLowerCase()) return QorvexRegistryAbi as Abi;
    if (a === this.d.passport.toLowerCase()) return PassportAttesterAbi as Abi;
    if (a === this.d.priceGuard.toLowerCase()) return PriceGuardAbi as Abi;
    if (a === this.d.intentBoard.toLowerCase()) return IntentBoardAbi as Abi;
    if (a === this.d.mandateVoting?.toLowerCase()) return MandateVotingAbi as Abi;
    if (a === this.d.trackRecordImporter?.toLowerCase()) return TrackRecordImporterAbi as Abi;
    if (a === this.d.backtestVerifier?.toLowerCase()) return BacktestVerifierAbi as Abi;
    if (a === this.d.filler?.toLowerCase()) return QorvexFillerAbi as Abi;
    if (this.classModules.get(a) === 'tranches') return TrancheManagerAbi as Abi;
    if (this.classModules.get(a) === 'hedge') return HedgeModuleAbi as Abi;
    return undefined;
  }

  private async ts(block: bigint): Promise<number> {
    let t = this.blockTs.get(block);
    if (t === undefined) {
      t = Number((await this.client.getBlock({ blockNumber: block })).timestamp);
      this.blockTs.set(block, t);
      if (this.blockTs.size > 5000) this.blockTs.clear();
    }
    return t;
  }

  async start(pollMs: number) {
    this.running = true;
    while (this.running) {
      try {
        await this.syncOnce();
      } catch (e) {
        console.error('[indexer]', (e as Error).message);
      }
      await new Promise((r) => setTimeout(r, pollMs));
    }
  }

  stop() {
    this.running = false;
  }

  async syncOnce() {
    const head = await this.client.getBlockNumber();
    const last = getMeta(this.db, 'lastBlock');
    // public chains: start at the deployment's block instead of genesis
    let from = last !== undefined && last !== null ? BigInt(last) + 1n : BigInt(this.d.startBlock ?? 0);
    while (from <= head) {
      const to = from + this.batch - 1n > head ? head : from + this.batch - 1n;
      await this.syncRange(from, to);
      setMeta(this.db, 'lastBlock', to.toString());
      from = to + 1n;
    }
  }

  private async syncRange(from: bigint, to: bigint) {
    // Factory first, so vaults created in this range are watched for the rest of it.
    const core = [
      this.d.factory, this.d.registry, this.d.passport, this.d.priceGuard, this.d.intentBoard,
      this.d.mandateVoting, this.d.trackRecordImporter, this.d.backtestVerifier, this.d.filler,
    ].filter(Boolean) as Address[];
    const coreLogs = await this.client.getLogs({ address: core, fromBlock: from, toBlock: to });
    for (const l of coreLogs) await this.handle(l);
    if (this.classModules.size > 0) {
      const classLogs = await this.client.getLogs({ address: [...this.classModules.keys()] as Address[], fromBlock: from, toBlock: to });
      for (const l of classLogs) await this.handle(l);
    }
    if (this.vaults.size > 0) {
      const vaultLogs = await this.client.getLogs({ address: [...this.vaults] as Address[], fromBlock: from, toBlock: to });
      for (const l of vaultLogs) await this.handle(l);
    }
    if (this.poolIds.size > 0) {
      const swaps = await this.client.getLogs({
        address: this.d.poolManager,
        event: SWAP_EVENT,
        args: { id: [...this.poolIds] as Hex[] },
        fromBlock: from,
        toBlock: to,
      });
      const ins = this.db.prepare('INSERT INTO prices (pool_id, block, ts, tick, sqrt_price, amount0, amount1) VALUES (?, ?, ?, ?, ?, ?, ?)');
      for (const s of swaps) {
        const a = s.args as any;
        ins.run(a.id, Number(s.blockNumber), await this.ts(s.blockNumber!), Number(a.tick), a.sqrtPriceX96.toString(), a.amount0.toString(), a.amount1.toString());
      }
    }
  }

  private async handle(l: Log) {
    const abi = this.abiFor(l.address);
    if (!abi) return;
    let decoded: { eventName: string; args: any };
    try {
      decoded = decodeEventLog({ abi, data: l.data, topics: l.topics }) as any;
    } catch {
      return;
    }
    const e: IndexedEvent = {
      id: `${l.transactionHash}:${l.logIndex}`,
      block: Number(l.blockNumber),
      ts: await this.ts(l.blockNumber!),
      tx: l.transactionHash!,
      logIndex: Number(l.logIndex),
      address: l.address.toLowerCase() as Address,
      name: decoded.eventName,
      args: decoded.args ?? {},
    };
    this.db
      .prepare('INSERT OR IGNORE INTO events (id, block, ts, tx, log_index, address, name, args) VALUES (?, ?, ?, ?, ?, ?, ?, ?)')
      .run(e.id, e.block, e.ts, e.tx, e.logIndex, e.address, e.name, toJson(e.args));
    if (e.name === 'ClassModuleSet') {
      const a = e.args as any;
      this.classModules.set(String(a.module).toLowerCase(), Number(a.class_) === 4 ? 'hedge' : 'tranches');
    }
    if (e.name === 'VaultCreated') {
      const a = e.args as any;
      this.vaults.add(a.vault.toLowerCase());
      this.poolIds.add(a.poolId);
      this.db
        .prepare('INSERT OR IGNORE INTO vaults (address, pool_id, curator, curator_key, sentinel, fee_bps, created_block, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)')
        .run(a.vault.toLowerCase(), a.poolId, a.curator, a.curatorKey, a.sentinel, Number(a.feeBps), e.block, e.ts);
    }
    for (const fn of this.listeners) fn(e);
  }
}

/** Typed queries over the indexed data used by the API. */
export function eventsFor(db: Db, address: string, names?: string[], limit = 500) {
  const rows = names?.length
    ? (db.prepare(`SELECT * FROM events WHERE address = ? AND name IN (${names.map(() => '?').join(',')}) ORDER BY block DESC, log_index DESC LIMIT ?`).all(address.toLowerCase(), ...names, limit) as any[])
    : (db.prepare('SELECT * FROM events WHERE address = ? ORDER BY block DESC, log_index DESC LIMIT ?').all(address.toLowerCase(), limit) as any[]);
  return rows.map((r) => ({ ...r, args: JSON.parse(r.args) }));
}

export function eventsByName(db: Db, name: string, limit = 500) {
  return (db.prepare('SELECT * FROM events WHERE name = ? ORDER BY block DESC, log_index DESC LIMIT ?').all(name, limit) as any[]).map((r) => ({
    ...r,
    args: JSON.parse(r.args),
  }));
}
