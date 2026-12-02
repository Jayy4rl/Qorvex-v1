import { Hono } from 'hono';
import { cors } from 'hono/cors';
import type { Address, PublicClient } from 'viem';
import {
  CONSENSUS_REASONS,
  ClassTokenAbi,
  CoinbaseVerifiedGateAbi,
  HedgeModuleAbi,
  MandateVotingAbi,
  TrancheManagerAbi,
  PassportAttesterAbi,
  QorvexRegistryAbi,
  QorvexVaultAbi,
  LocalTokenAbi,
  describeMandate,
  readVaultState,
  value,
  type Deployment,
} from '@qorvex/sdk';
import { getMeta, toJson, type Db } from './db.js';
import { eventsByName, eventsFor, type Indexer } from './indexer.js';
import type { IntentRelay } from './relay.js';
import type { Monitor } from './monitor.js';
import type { OrderBook } from './orders.js';
import { classModules } from './classes.js';

interface Deps {
  client: PublicClient;
  db: Db;
  d: Deployment;
  indexer: Indexer;
  relay: IntentRelay;
  monitor: Monitor;
  local: boolean;
  demo?: boolean;
  onAdvance?: () => Promise<void>;
  faucet?: (to: Address) => Promise<void>;
  orders?: OrderBook;
  /** Local Coinbase Verifications stand-in (attest + index for an address). */
  verify?: (to: Address) => Promise<unknown>;
  /** Local Brevis bridge runner. */
  brevis?: (args: string[]) => Promise<any>;
}

const json = (c: any, x: unknown, status = 200) => c.body(toJson(x), status, { 'content-type': 'application/json' });

/** Ledger history from Checkpoint events, oldest first. */
function ledgerHistory(db: Db, vault: string) {
  return eventsFor(db, vault, ['Checkpoint'], 10_000)
    .reverse()
    .map((e) => ({ ts: e.ts, epoch: Number(e.args.epoch), priceOk: e.args.priceOk, alpha: e.args.alphaIndex, hwm: e.args.highWaterMark, feeShares: e.args.feeShares, tvl: e.args.tvl, capacity: e.args.capacity, attestation: e.args.attestation }));
}

/** Alpha vs HODL over a trailing window: ratio of alpha indices (1e18 scaled), in bps. */
function trailingAlphaBps(hist: ReturnType<typeof ledgerHistory>, nowAlpha: bigint, nowTs: number, days?: number): number | null {
  const ok = hist.filter((h) => h.priceOk);
  const start = days === undefined ? { alpha: '1000000000000000000' } : [...ok].reverse().find((h) => h.ts <= nowTs - days * 86400) ?? ok[0];
  if (!start) return days === undefined ? Number(((nowAlpha - 10n ** 18n) * 10_000n) / 10n ** 18n) : null;
  const a0 = BigInt(start.alpha as any);
  if (a0 === 0n) return null;
  return Number(((nowAlpha - a0) * 10_000n) / a0);
}

export function buildApi(deps: Deps) {
  const { client, db, d, relay, monitor } = deps;
  const app = new Hono();
  app.use('*', cors());

  app.get('/health', async (c) => json(c, { ok: true, chainId: d.chainId, local: deps.local, demo: !!deps.demo, block: await client.getBlockNumber(), indexedBlock: Number(getMeta(db, 'lastBlock') ?? -1), vaults: deps.indexer.vaultList().length }));
  app.get('/deployment', (c) => json(c, d));

  async function summary(v: Address) {
    const s = await readVaultState(client, d, v);
    const hist = ledgerHistory(db, v);
    const now = Number((await client.getBlock()).timestamp);
    const rebalances = eventsFor(db, v, ['IntentExecuted'], 10_000);
    const tvl = s.vaultValue;
    const cap = s.capacityCap < s.mandate.maxTvl ? s.capacityCap : s.mandate.maxTvl;
    return {
      ...s,
      consensusReason: CONSENSUS_REASONS[s.consensus.reason],
      tvl,
      cap,
      alphaBps: { d30: trailingAlphaBps(hist, s.alphaIndex, now, 30), d90: trailingAlphaBps(hist, s.alphaIndex, now, 90), inception: trailingAlphaBps(hist, s.alphaIndex, now) },
      maxDrawdownBps: s.peakAlpha > 0n ? Number(((s.peakAlpha - (s.alphaIndex < s.peakAlpha ? s.alphaIndex : s.peakAlpha)) * 10_000n) / s.peakAlpha) : 0,
      rebalanceCount: rebalances.length,
      shareClasses: ['Standard'],
    };
  }

  app.get('/vaults', async (c) => {
    const list = await Promise.all(deps.indexer.vaultList().map((v) => summary(v).catch(() => null)));
    const out = list.filter(Boolean) as any[];
    // Default sort: alpha, not APR (PRD §8.1).
    out.sort((a, b) => Number(b.alphaIndex - a.alphaIndex));
    return json(c, out);
  });

  app.get('/vaults/:addr', async (c) => {
    const v = c.req.param('addr') as Address;
    const s = await summary(v);
    const changes = eventsByName(db, 'ChangeQueued', 1000)
      .filter((e) => (e.args.vault as string).toLowerCase() === v.toLowerCase())
      .map((e) => ({ id: e.args.id, kind: e.args.kind, eta: e.args.eta, ts: e.ts }));
    const changeStatus = await Promise.all(
      changes.map(async (ch) => {
        const r = (await client.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'getChange', args: [BigInt(ch.id)] })) as any;
        let mandate;
        if (Number(r.kind) === 0) mandate = await client.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'pendingMandate', args: [BigInt(ch.id)] });
        return { ...ch, status: ['none', 'queued', 'executed', 'vetoed', 'cancelled'][Number(r.status)], proposer: r.proposer, mandate };
      }),
    );
    return json(c, { ...s, mandateText: describeMandate(s.mandate), changes: changeStatus });
  });

  app.get('/vaults/:addr/events', (c) => {
    const names = c.req.query('names')?.split(',').filter(Boolean);
    return json(c, eventsFor(db, c.req.param('addr'), names, Number(c.req.query('limit') ?? 500)));
  });

  app.get('/vaults/:addr/ledger', (c) => json(c, ledgerHistory(db, c.req.param('addr'))));

  app.get('/vaults/:addr/intents', (c) =>
    json(c, {
      executed: eventsFor(db, c.req.param('addr'), ['IntentExecuted', 'IntentRejected'], 500),
      relayed: relay.list(c.req.param('addr')),
    }),
  );

  app.get('/vaults/:addr/queue', async (c) => {
    const v = c.req.param('addr') as Address;
    const queued = eventsFor(db, v, ['WithdrawQueued'], 1000);
    const rows = await Promise.all(
      queued.map(async (e) => {
        const r = (await client.readContract({ address: v, abi: QorvexVaultAbi, functionName: 'requests', args: [BigInt(e.args.requestId)] })) as any;
        const b = (await client.readContract({ address: v, abi: QorvexVaultAbi, functionName: 'batches', args: [r[3]] })) as any;
        return { requestId: e.args.requestId, owner: r[0], receiver: r[1], shares: r[2], batchId: r[3], claimed: r[4], processed: b[6], junior: b[7], ts: e.ts };
      }),
    );
    return json(c, rows);
  });

  app.get('/curators/:addr/passport', async (c) => {
    const curator = c.req.param('addr') as Address;
    const [p, avg] = (await client.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'passportOf', args: [curator] })) as any;
    const tiers = (await client.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'getTiers' })) as any[];
    const attestations = eventsByName(db, 'EpochAttested', 5000).filter((e) => (e.args.curator as string).toLowerCase() === curator.toLowerCase());
    const vaults = (await client.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'curatorVaults', args: [curator] })) as Address[];
    const importedEpochs = await client.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'importedEpochs', args: [curator] });
    return json(c, { curator, passport: p, importedEpochs, avgAlphaBps: avg, tier: Number(p.tier), tierName: tiers[Number(p.tier)]?.name, tiers, attestations, vaults, schema: d.passportSchema, eas: d.eas });
  });

  /** Machine-readable passports for allocators (PRD §8.3). */
  app.get('/passports', async (c) => {
    const curators = [...new Set((db.prepare('SELECT curator FROM vaults').all() as any[]).map((r) => r.curator as Address))];
    const out = await Promise.all(
      curators.map(async (cur) => {
        const [p, avg] = (await client.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'passportOf', args: [cur] })) as any;
        return { curator: cur, tier: Number(p.tier), epochs: Number(p.epochs), avgAlphaBps: avg, currentDrawdownBps: Number(p.currentDrawdownBps), worstDrawdownBps: Number(p.worstDrawdownBps), lastAttestation: p.lastUid };
      }),
    );
    return json(c, out);
  });

  /** Portfolio: position value, value had you held (your own deposited tokens), alpha, fees, queued exits. */
  app.get('/portfolio/:user', async (c) => {
    const user = (c.req.param('user') as string).toLowerCase();
    const out = [];
    for (const v of deps.indexer.vaultList()) {
      const shares = (await client.readContract({ address: v, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [user as Address] })) as bigint;
      const evs = eventsFor(db, v, ['Deposited', 'WithdrawInstant', 'WithdrawQueued', 'Transfer'], 100_000).reverse();
      let b0 = 0n, b1 = 0n, held = 0n, deposited0 = 0n, deposited1 = 0n;
      const queued: any[] = [];
      for (const e of evs) {
        const a = e.args;
        if (e.name === 'Deposited' && String(a.receiver).toLowerCase() === user) {
          b0 += BigInt(a.amount0); b1 += BigInt(a.amount1); held += BigInt(a.shares);
          deposited0 += BigInt(a.amount0); deposited1 += BigInt(a.amount1);
        } else if ((e.name === 'WithdrawInstant' || e.name === 'WithdrawQueued') && String(a.owner).toLowerCase() === user && held > 0n) {
          const s = BigInt(a.shares) > held ? held : BigInt(a.shares);
          b0 -= (b0 * s) / held; b1 -= (b1 * s) / held; held -= s;
          if (e.name === 'WithdrawQueued') queued.push({ requestId: a.requestId, shares: a.shares });
        }
      }
      if (shares === 0n && queued.length === 0 && deposited0 + deposited1 === 0n) continue;
      const s = await readVaultState(client, d, v);
      const price = s.consensus.ok ? s.consensus.refSqrtPriceX96 : s.sqrtPriceX96;
      const positionValue = s.totalSupply > 0n ? (s.vaultValue * shares) / s.totalSupply : 0n;
      const hodlValue = value(b0, b1, price);
      out.push({ vault: v, name: s.name, shares, positionValue, hodlValue, alphaBps: hodlValue > 0n ? Number(((positionValue - hodlValue) * 10_000n) / hodlValue) : 0, deposited0, deposited1, queued, poolKey: s.poolKey });
    }
    const alerts = monitor.list(undefined, 50);
    return json(c, { user, positions: out, alerts });
  });

  app.get('/prices/:poolId', (c) => {
    const rows = db.prepare('SELECT ts, tick, sqrt_price AS sqrtPrice, amount0, amount1 FROM prices WHERE pool_id = ? ORDER BY ts ASC LIMIT 20000').all(c.req.param('poolId'));
    return json(c, rows);
  });

  app.get('/alerts', (c) => json(c, monitor.list(c.req.query('vault'))));

  app.get('/intents', (c) => json(c, relay.list(c.req.query('vault'), c.req.query('status'))));
  app.post('/intents', async (c) => {
    try {
      const body = await c.req.json();
      return json(c, await relay.post(body), 201);
    } catch (e) {
      return json(c, { error: (e as Error).message }, 400);
    }
  });

  // ---------------------------------------------------------------- UniswapX order book (netting filler)
  app.get('/orders', (c) => json(c, deps.orders?.list(c.req.query('status'), c.req.query('swapper')) ?? []));
  app.post('/orders', async (c) => {
    if (!deps.orders) return json(c, { error: 'no UniswapX reactor in this deployment' }, 400);
    try {
      return json(c, await deps.orders.post(await c.req.json()), 201);
    } catch (e) {
      return json(c, { error: (e as Error).message }, 400);
    }
  });

  // ---------------------------------------------------------------- mandate changes + depositor voting
  app.get('/vaults/:addr/changes', async (c) => {
    const vault = c.req.param('addr').toLowerCase();
    const queued = eventsByName(db, 'ChangeQueued').filter((e) => String(e.args.vault).toLowerCase() === vault);
    const out = await Promise.all(
      queued.map(async (e) => {
        const id = BigInt(e.args.id as any);
        const ch = (await client.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'getChange', args: [id] })) as any;
        let objectionBps: bigint | null = null;
        let blocked = false;
        if (d.mandateVoting) {
          [objectionBps, blocked] = (await Promise.all([
            client.readContract({ address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'objectionBps', args: [id] }),
            client.readContract({ address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'isBlocked', args: [id] }),
          ])) as [bigint, boolean];
        }
        return { id, kind: Number(ch.kind), status: Number(ch.status), eta: Number(ch.eta), proposer: ch.proposer, data: ch.data, queuedAt: e.ts, objectionBps, blocked };
      }),
    );
    return json(c, out.reverse());
  });

  // ---------------------------------------------------------------- share classes
  app.get('/vaults/:addr/classes', async (c) => {
    const vault = c.req.param('addr') as Address;
    const m = await classModules(client, d, vault);
    const res: any = { tranches: null, hedge: null };
    if (m.tranches) {
      const tm = m.tranches;
      const r = (fn: string, args: any[] = []) => client.readContract({ address: tm, abi: TrancheManagerAbi, functionName: fn as any, args: args as any });
      const [senior, junior, verified, seniorToken, juniorToken, verifiedToken, lastEpoch, juniorShare, maxCover] = await Promise.all([
        r('pool', [1]), r('pool', [2]), r('pool', [3]), r('seniorToken'), r('juniorToken'), r('verifiedToken'), r('lastEpoch'), r('juniorAlphaShareBps'), r('maxCoverBps'),
      ]);
      const supply = (t: any) => client.readContract({ address: t, abi: ClassTokenAbi, functionName: 'totalSupply' });
      res.tranches = {
        address: tm, lastEpoch, juniorAlphaShareBps: juniorShare, maxCoverBps: maxCover,
        classes: [
          { id: 1, name: 'Senior', token: seniorToken, pool: senior, supply: await supply(seniorToken) },
          { id: 2, name: 'Junior', token: juniorToken, pool: junior, supply: await supply(juniorToken) },
          { id: 3, name: 'Verified senior', token: verifiedToken, pool: verified, supply: await supply(verifiedToken) },
        ],
      };
    }
    if (m.hedge) {
      const hm = m.hedge;
      const r = (fn: string) => client.readContract({ address: hm, abi: HedgeModuleAbi, functionName: fn as any });
      const [token, poolShares, active, size, strike, marginAssets, classValue, exposure0, netDelta0] = await Promise.all([
        r('classToken'), r('poolShares'), r('hedgeActive'), r('hedgeSize'), r('hedgeStrike'), r('marginAssets'), r('classValue'), r('exposure0'), r('netDelta0'),
      ]);
      res.hedge = { address: hm, token, supply: await client.readContract({ address: token as Address, abi: ClassTokenAbi, functionName: 'totalSupply' }), poolShares, active, size, strike, marginAssets, classValue, exposure0, netDelta0 };
    }
    return json(c, res);
  });

  app.get('/verified/:addr', async (c) => {
    if (!d.verifiedGate) return json(c, { verified: false, available: false });
    const verified = await client.readContract({ address: d.verifiedGate, abi: CoinbaseVerifiedGateAbi, functionName: 'isVerified', args: [c.req.param('addr') as Address] });
    return json(c, { verified, available: true });
  });

  // ---------------------------------------------------------------- Brevis (release 4)
  app.get('/brevis/records', (c) =>
    json(c, {
      imports: eventsByName(db, 'Imported'),
      backtests: eventsByName(db, 'BacktestVerified'),
    }),
  );

  if (deps.local) {
    /** Local only: Coinbase-attester stand-in issues + indexes a "Verified Account" attestation. */
    app.post('/dev/coinbase-verify', async (c) => {
      try {
        const { address } = await c.req.json();
        return json(c, await deps.verify!(address));
      } catch (e) {
        return json(c, { error: (e as Error).message }, 400);
      }
    });
  }
  if (deps.demo) {
    /** Demo (local + testnet): the Brevis bridge proves a curator's history from the legacy passport deployment. */
    app.post('/dev/brevis/import', async (c) => {
      try {
        const { curator } = await c.req.json();
        return json(c, await deps.brevis!(['import', '-curator', curator]));
      } catch (e) {
        return json(c, { error: (e as Error).message }, 400);
      }
    });
    /** Local only: private backtest of a range strategy over the venue pool's swap history. */
    app.post('/dev/brevis/backtest', async (c) => {
      try {
        const b = await c.req.json();
        const args = ['backtest'];
        for (const k of ['k-ticks', 't-ticks', 'salt', 'min-ticks', 'max-ticks', 'max-rebalances', 'notional']) {
          if (b[k] !== undefined) args.push(`-${k}`, String(b[k]));
        }
        if (b.dryRun) args.push('-dry-run');
        return json(c, await deps.brevis!(args));
      } catch (e) {
        return json(c, { error: (e as Error).message }, 400);
      }
    });
  }

  if (deps.local) {
    /** Local only: move chain time forward (epochs are 24h) and refresh the oracle. */
    app.post('/dev/advance', async (c) => {
      const { seconds = 86400 } = await c.req.json().catch(() => ({}));
      await client.request({ method: 'evm_increaseTime' as any, params: [Number(seconds)] as any });
      await client.request({ method: 'evm_mine' as any, params: [] as any });
      await deps.onAdvance?.();
      return json(c, { advanced: seconds });
    });
  }
  if (deps.demo) {
    /** Demo (local + testnet): mint test tokens. */
    app.post('/dev/faucet', async (c) => {
      const { address } = await c.req.json();
      await deps.faucet?.(address);
      return json(c, { funded: address });
    });
  }
  return app;
}

export { LocalTokenAbi };
