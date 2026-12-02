import type { Address, Hex, PublicClient, WalletClient } from 'viem';
import { IntentBoardAbi, IntentVerifierAbi, QorvexRegistryAbi, deserializeIntent, intentDigest, intentDomain, INTENT_TYPES, serializeIntent, type Deployment, type RebalanceIntent } from '@qorvex/sdk';
import { toJson, type Db } from './db.js';

/**
 * Public intent relay (PRD §5): anyone can post a signed intent and anyone can read them. The relay cannot alter
 * an intent (the signature would break) and cannot block one (curators may submit directly, or post to the
 * on-chain IntentBoard that Reactive Network watches). It only rejects intents whose signature does not verify
 * against the vault's registered curator key (EOA or ERC-1271), to keep spam out of its own list.
 */
export class IntentRelay {
  constructor(
    private readonly client: PublicClient,
    private readonly db: Db,
    private readonly d: Deployment,
    private readonly poster?: WalletClient,
  ) {
    // submitter tips (curator-signed TipAuthorization) travel with the intent
    for (const col of ['tip TEXT', 'tip_sig TEXT']) {
      try {
        db.exec(`ALTER TABLE intents ADD COLUMN ${col}`);
      } catch {
        // column exists
      }
    }
  }

  async post(raw: { intent: any; signature: Hex; tip?: string; tipSignature?: Hex }) {
    const intent = deserializeIntent(raw.intent);
    const key = (await this.client.readContract({
      address: this.d.registry,
      abi: QorvexRegistryAbi,
      functionName: 'curatorKeyOf',
      args: [intent.vault],
    })) as Address;
    if (key === '0x0000000000000000000000000000000000000000') throw new Error('unknown vault');
    // viem's verifyTypedData supports both EOA and ERC-1271 (smart account) signers.
    const valid = await this.client.verifyTypedData({
      address: key,
      domain: intentDomain(this.d.chainId, this.d.intentVerifier),
      types: INTENT_TYPES,
      primaryType: 'RebalanceIntent',
      message: intent as any,
      signature: raw.signature,
    });
    if (!valid) throw new Error('signature does not match the vault curator key');
    const tip = raw.tip ? BigInt(raw.tip) : 0n;
    if (tip > 0n) {
      const tipOk = (await this.client.readContract({
        address: this.d.intentVerifier,
        abi: IntentVerifierAbi,
        functionName: 'checkTip',
        args: [intent as any, tip, raw.tipSignature ?? '0x'],
      })) as boolean;
      if (!tipOk) throw new Error('tip signature does not match the vault curator key');
    }
    const digest = intentDigest(this.d.chainId, this.d.intentVerifier, intent);
    const now = Math.floor(Date.now() / 1000);
    this.db
      .prepare(
        'INSERT OR IGNORE INTO intents (digest, vault, nonce, intent, signature, status, reason, submitted_tx, created_at, updated_at, tip, tip_sig) VALUES (?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?, ?, ?)',
      )
      .run(digest, intent.vault.toLowerCase(), intent.nonce.toString(), toJson(serializeIntent(intent)), raw.signature, 'pending', now, now, tip.toString(), raw.tipSignature ?? null);
    let boardTx: Hex | undefined;
    if (this.poster) {
      // Mirror on-chain so Reactive Network can submit it when due without any keeper.
      boardTx = await this.poster.writeContract({
        address: this.d.intentBoard,
        abi: IntentBoardAbi,
        functionName: 'postIntent',
        args: [intent as any, raw.signature],
        chain: this.poster.chain,
        account: this.poster.account!,
      });
    }
    return { digest, boardTx };
  }

  list(vault?: string, status?: string) {
    let q = 'SELECT * FROM intents';
    const args: any[] = [];
    const where: string[] = [];
    if (vault) (where.push('vault = ?'), args.push(vault.toLowerCase()));
    if (status) (where.push('status = ?'), args.push(status));
    if (where.length) q += ' WHERE ' + where.join(' AND ');
    q += ' ORDER BY created_at DESC LIMIT 200';
    return (this.db.prepare(q).all(...args) as any[]).map((r) => ({ ...r, intent: JSON.parse(r.intent) }));
  }

  due(nowSec: number): { digest: string; intent: RebalanceIntent; signature: Hex; tip: bigint; tipSignature: Hex }[] {
    return (this.db.prepare("SELECT * FROM intents WHERE status = 'pending'").all() as any[])
      .map((r) => ({
        digest: r.digest,
        intent: deserializeIntent(JSON.parse(r.intent)),
        signature: r.signature as Hex,
        tip: BigInt(r.tip ?? '0'),
        tipSignature: (r.tip_sig ?? '0x') as Hex,
      }))
      .filter((x) => Number(x.intent.validAfter) <= nowSec);
  }

  mark(digest: string, status: string, reason?: string, tx?: string) {
    this.db
      .prepare('UPDATE intents SET status = ?, reason = ?, submitted_tx = COALESCE(?, submitted_tx), updated_at = ? WHERE digest = ?')
      .run(status, reason ?? null, tx ?? null, Math.floor(Date.now() / 1000), digest);
  }
}
