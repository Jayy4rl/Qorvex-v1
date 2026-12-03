import { serve } from '@hono/node-server';
import type { Address, Hex } from 'viem';
import { LocalTokenAbi, type PoolKey } from '@qorvex/sdk';
import { DataStreamsApiClient, LocalDonSigner, type ReportSource } from '@qorvex/sdk/node';
import { loadConfig } from './config.js';
import { clients } from './chain.js';
import { openDb } from './db.js';
import { Indexer } from './indexer.js';
import { IntentRelay } from './relay.js';
import { Keeper, venuePriceSource } from './keeper.js';
import { Monitor } from './monitor.js';
import { buildApi } from './api.js';
import { MarketSimulator, poolIdOf } from './market.js';
import { CuratorBot } from './curatorBot.js';
import { OrderBook, Filler } from './orders.js';
import { ClassKeeper } from './classes.js';
import { coinbaseVerify, runBrevisBridge } from './integrations.js';

const ANVIL_KEYS: Record<string, Hex> = {
  keeper: '0x2a871d0798f97d79848a013d4936a73bf4cc922c825d33c1cf7073dff6d409c6', // anvil #9
  market: '0xdbda1821b80551c9d65939329250298aa3472ba22feea921c0cf5d620ea67b97', // anvil #8
  deployer: '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80', // anvil #0 (indexer admin)
  coinbaseAttester: '0x92db14e403b83dfe3df233f83dfa3a0d7096f21ca9b0d6d6b8d88b2b4ec1564e', // anvil #6
};

async function main() {
  const cfg = loadConfig();
  const { publicClient, wallet } = clients(cfg);
  const d = cfg.deployment;
  const db = openDb(cfg.dbPath);
  const monitor = new Monitor(db, cfg.alertWebhook);

  const keeperKey = cfg.keeperKey ?? (cfg.local ? ANVIL_KEYS.keeper : undefined);
  const keeperWallet = wallet(keeperKey);
  const relay = new IntentRelay(publicClient, db, d, keeperWallet);
  const indexer = new Indexer(publicClient, db, d, BigInt(process.env.LOG_BATCH ?? 2000));
  indexer.onEvent((e) => monitor.onEvent(e));
  indexer.onEvent((e) => {
    if (e.name === 'IntentExecuted') {
      db.prepare("UPDATE intents SET status = 'executed', updated_at = ? WHERE vault = ? AND nonce = ? AND status != 'executed'").run(e.ts, e.address, String((e.args as any).nonce));
    }
  });

  const tokens = { currency0: d.token0, currency1: d.token1 };
  const qorvexKey: PoolKey = { ...tokens, fee: d.poolFee, tickSpacing: d.tickSpacing, hooks: d.hook };
  const venueKey: PoolKey = { ...tokens, fee: d.poolFee, tickSpacing: d.tickSpacing, hooks: '0x0000000000000000000000000000000000000000' };

  let reports: ReportSource | undefined;
  if (cfg.priceMode === 'chainlink') {
    if (cfg.dataStreamsKey && cfg.dataStreamsSecret) reports = new DataStreamsApiClient(cfg.dataStreamsKey, cfg.dataStreamsSecret, cfg.dataStreamsUrl);
    else console.warn('[prices] PRICE_MODE=chainlink but DATA_STREAMS_API_KEY/SECRET are not set: price pushing disabled (anyone else may push reports)');
  } else if (cfg.priceMode === 'local') {
    if (!d.dataStreamsVerifier) throw new Error('local price mode needs dataStreamsVerifier in the deployment file');
    if (!cfg.local && !cfg.oracleKeys?.length) throw new Error('PRICE_MODE=local on a public chain needs ORACLE_SIGNER_KEYS (the operator-held oracle set)');
    reports = new LocalDonSigner(publicClient, d.dataStreamsVerifier, venuePriceSource(publicClient, d, poolIdOf(venueKey)), cfg.oracleKeys);
  }

  const orders = d.uniswapXReactor ? new OrderBook(publicClient, db, d) : undefined;
  const filler = orders && keeperWallet && d.filler ? new Filler(publicClient, keeperWallet, d, orders, qorvexKey) : undefined;
  const classKeeper = keeperWallet ? new ClassKeeper(publicClient, keeperWallet, d, monitor, () => indexer.vaultList()) : undefined;
  const keeper = keeperWallet
    ? new Keeper(publicClient, keeperWallet, d, relay, monitor, () => indexer.vaultList(), reports, 30, filler)
    : undefined;
  if (!keeper) console.warn('[keeper] no KEEPER_PRIVATE_KEY: keeper disabled (Reactive Network or anyone else submits)');

  let market: MarketSimulator | undefined;
  let bot: CuratorBot | undefined;
  if (cfg.demo) {
    const mw = wallet(cfg.marketSimKey ?? (cfg.local ? ANVIL_KEYS.market : undefined));
    if (!mw) throw new Error('DEMO=1 needs MARKET_SIM_KEY');
    market = new MarketSimulator(publicClient, mw, d, qorvexKey, venueKey, 25, orders);
    await market.init();
    if (cfg.curatorBotKey && d.demoVault) {
      bot = new CuratorBot(publicClient, wallet(cfg.curatorBotKey)!, d, relay, d.demoVault, venueKey);
    }
  }

  const app = buildApi({
    client: publicClient,
    db,
    d,
    indexer,
    relay,
    monitor,
    local: cfg.local,
    demo: cfg.demo,
    orders,
    verify: cfg.local
      ? (to: Address) => coinbaseVerify(publicClient, wallet(ANVIL_KEYS.coinbaseAttester)!, wallet(ANVIL_KEYS.deployer)!, d, to)
      : undefined,
    brevis: cfg.demo ? (args: string[]) => runBrevisBridge(args, cfg.rpcUrl, cfg.deploymentPath) : undefined,
    onAdvance: async () => {
      const now = Number((await publicClient.getBlock()).timestamp);
      await keeper?.pushPrice(now, true);
      await keeper?.tick();
    },
    faucet: async (to: Address) => {
      const w = wallet(cfg.marketSimKey ?? ANVIL_KEYS.market)!; // test tokens: anyone may mint
      for (const [t, amt] of [[d.weth, 100n * 10n ** 18n], [d.usdc, 300_000n * 10n ** 6n]] as const) {
        const hash = await w.writeContract({ address: t, abi: LocalTokenAbi, functionName: 'mint', args: [to, amt], chain: w.chain, account: w.account! });
        await publicClient.waitForTransactionReceipt({ hash });
      }
    },
  });
  serve({ fetch: app.fetch, port: cfg.port });
  console.log(`[api] listening on :${cfg.port} (chain ${d.chainId}, local=${cfg.local}, demo=${cfg.demo})`);

  void indexer.start(cfg.pollMs);
  // Single serialized loop for transactions from the service's accounts.
  let i = 0;
  for (;;) {
    try {
      if (market && i % 3 === 0) await market.tick();
      if (bot) await bot.tick();
      if (keeper) await keeper.tick();
      if (filler || classKeeper) {
        const now = Number((await publicClient.getBlock()).timestamp);
        if (filler) await filler.tick(now);
        if (classKeeper) await classKeeper.tick(now);
      }
      if (i % 5 === 0) await monitor.poll(publicClient, d, indexer.vaultList());
    } catch (e) {
      console.error('[loop]', (e as Error).message.split('\n')[0]);
    }
    i++;
    await new Promise((r) => setTimeout(r, cfg.pollMs * 2));
  }
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
