import { keccak256, type Address, type Hex, type PublicClient, type WalletClient } from 'viem';
import {
  QorvexFillerAbi,
  QorvexVaultAbi,
  deserializeOrder,
  encodeExclusiveDutchOrder,
  permit2Domain,
  EXCLUSIVE_DUTCH_ORDER_WITNESS_TYPES,
  serializeOrder,
  type Deployment,
  type ExclusiveDutchOrder,
  type PoolKey,
  type RebalanceIntent,
} from '@qorvex/sdk';
import { toJson, type Db } from './db.js';

export interface StoredOrder {
  hash: Hex;
  order: ExclusiveDutchOrder;
  signature: Hex;
  status: string;
  created_at: number;
}

/**
 * UniswapX order book for the Qorvex filler (PRD §4 netting). Swappers post signed ExclusiveDutchOrders (Permit2
 * witness); the filler crosses them against due vault rebalances (QorvexFiller.fillNetted: the vault's swap leg is
 * the counterparty, with the rebate floor enforced on-chain), and fills the rest through the Qorvex pool
 * (fillViaPool) so the flow pays the vault's LPs.
 */
export class OrderBook {
  constructor(private readonly client: PublicClient, private readonly db: Db, private readonly d: Deployment) {
    db.exec(`CREATE TABLE IF NOT EXISTS orders (
      hash TEXT PRIMARY KEY, swapper TEXT, order_json TEXT, signature TEXT, status TEXT, reason TEXT, fill_tx TEXT,
      created_at INTEGER, updated_at INTEGER)`);
  }

  async post(raw: { order: any; signature: Hex }) {
    const order = deserializeOrder(raw.order);
    if (!this.d.uniswapXReactor || order.info.reactor.toLowerCase() !== this.d.uniswapXReactor.toLowerCase()) {
      throw new Error('order is not for the local UniswapX reactor');
    }
    // Permit2 witness signature by the swapper (EOA or ERC-1271)
    const ok = await this.client.verifyTypedData({
      address: order.info.swapper,
      domain: permit2Domain(this.d.chainId, this.d.permit2),
      types: EXCLUSIVE_DUTCH_ORDER_WITNESS_TYPES,
      primaryType: 'PermitWitnessTransferFrom',
      message: {
        permitted: { token: order.input.token, amount: order.input.endAmount },
        spender: order.info.reactor,
        nonce: order.info.nonce,
        deadline: order.info.deadline,
        witness: {
          info: order.info,
          decayStartTime: order.decayStartTime,
          decayEndTime: order.decayEndTime,
          exclusiveFiller: order.exclusiveFiller,
          exclusivityOverrideBps: order.exclusivityOverrideBps,
          inputToken: order.input.token,
          inputStartAmount: order.input.startAmount,
          inputEndAmount: order.input.endAmount,
          outputs: order.outputs,
        },
      } as any,
      signature: raw.signature,
    });
    if (!ok) throw new Error('signature does not match the swapper');
    const hash = keccak256(encodeExclusiveDutchOrder(order));
    const now = Math.floor(Date.now() / 1000);
    this.db
      .prepare('INSERT OR IGNORE INTO orders (hash, swapper, order_json, signature, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .run(hash, order.info.swapper.toLowerCase(), toJson(serializeOrder(order)), raw.signature, 'open', now, now);
    return { hash };
  }

  list(status?: string, swapper?: string) {
    const where: string[] = [];
    const args: any[] = [];
    if (status) (where.push('status = ?'), args.push(status));
    if (swapper) (where.push('swapper = ?'), args.push(swapper.toLowerCase()));
    const rows = this.db
      .prepare(`SELECT * FROM orders ${where.length ? 'WHERE ' + where.join(' AND ') : ''} ORDER BY created_at DESC LIMIT 200`)
      .all(...args) as any[];
    return rows.map((r) => ({ ...r, order: JSON.parse(r.order_json), order_json: undefined }));
  }

  open(nowSec: number): StoredOrder[] {
    const rows = this.db.prepare("SELECT * FROM orders WHERE status = 'open' ORDER BY created_at").all() as any[];
    const out: StoredOrder[] = [];
    for (const r of rows) {
      const order = deserializeOrder(JSON.parse(r.order_json));
      if (Number(order.info.deadline) < nowSec) {
        this.mark(r.hash, 'expired');
        continue;
      }
      out.push({ hash: r.hash, order, signature: r.signature, status: r.status, created_at: r.created_at });
    }
    return out;
  }

  mark(hash: string, status: string, reason?: string, tx?: string) {
    this.db
      .prepare('UPDATE orders SET status = ?, reason = ?, fill_tx = COALESCE(?, fill_tx), updated_at = ? WHERE hash = ?')
      .run(status, reason ?? null, tx ?? null, Math.floor(Date.now() / 1000), hash);
  }
}

const signed = (o: StoredOrder) => ({ order: encodeExclusiveDutchOrder(o.order), sig: o.signature });

/** Operates QorvexFiller with the keeper account. */
export class Filler {
  constructor(
    private readonly client: PublicClient,
    private readonly wallet: WalletClient,
    private readonly d: Deployment,
    private readonly book: OrderBook,
    private readonly qorvexKey: PoolKey,
    private readonly minAgeSec = 20,
  ) {}

  private async send(functionName: 'fillNetted' | 'fillViaPool', args: any[]) {
    const { request } = await this.client.simulateContract({
      address: this.d.filler!,
      abi: QorvexFillerAbi,
      functionName,
      args,
      account: this.wallet.account!,
    } as any);
    const gas = ((await this.client.estimateContractGas(request as any)) * 13n) / 10n; // headroom for concurrent state changes
    const hash = await this.wallet.writeContract({ ...(request as any), gas });
    const r = await this.client.waitForTransactionReceipt({ hash });
    return { hash, ok: r.status === 'success' };
  }

  /**
   * Try to execute a due intent with its rebalance swap crossed against an open order going the other way.
   * Returns the tx hash when it netted; undefined when no order fits (the caller then executes normally).
   */
  async tryNet(intent: RebalanceIntent, signature: Hex, tip: bigint, tipSignature: Hex, now: number): Promise<Hex | undefined> {
    if (!this.d.filler) return undefined;
    for (const o of this.book.open(now)) {
      const job = {
        vault: intent.vault,
        intent,
        signature,
        maxNetIn: o.order.input.endAmount * 4n, // vault side bound; the order's own amounts cap what is crossed
        tip,
        tipSignature,
      };
      try {
        const r = await this.send('fillNetted', [[signed(o)], job]);
        if (r.ok) {
          this.book.mark(o.hash, 'filled', `netted against ${intent.vault} intent ${intent.nonce}`, r.hash);
          return r.hash;
        }
      } catch {
        // direction or size does not fit this rebalance: try the next order
      }
    }
    return undefined;
  }

  /** Orders nobody netted within `minAgeSec` are filled through the Qorvex pool. */
  async tick(now: number) {
    if (!this.d.filler) return;
    for (const o of this.book.open(now)) {
      if (now - o.created_at < this.minAgeSec) continue;
      try {
        const r = await this.send('fillViaPool', [[signed(o)], this.qorvexKey]);
        this.book.mark(o.hash, r.ok ? 'filled' : 'failed', r.ok ? 'routed through the Qorvex pool' : 'reverted', r.hash);
      } catch (e) {
        const msg = (e as Error).message.split('\n')[0];
        // a decaying order may become fillable later; give up only at its deadline
        this.book.mark(o.hash, 'open', `waiting: ${msg.slice(0, 160)}`);
      }
    }
  }
}

/** Reads the vault's curator-funded tip escrow (to decide whether a tip can be paid). */
export async function tipEscrow(client: PublicClient, vault: Address): Promise<bigint> {
  return (await client.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'tipShares' })) as bigint;
}
