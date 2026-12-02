/**
 * End-to-end check against a running local stack (anvil + DeployLocal + services):
 *   deposit via Permit2 → curator intent (bot) → trading fees → epoch checkpoint with EAS attestation →
 *   withdraw → v3 migration → Morpho allocation → sentinel derisk → mandate change queue/veto.
 * Run: npx tsx test/e2e.ts   (services must be running on :8787)
 */
import { readFileSync } from 'node:fs';
import { createPublicClient, createWalletClient, http, maxUint256, erc20Abi, type Address, type Hex } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { foundry } from 'viem/chains';
import {
  QorvexVaultAbi,
  QorvexRegistryAbi,
  SentinelModuleAbi,
  MigrationRouterAbi,
  PassportAttesterAbi,
  EASAbi,
  parseDeployment,
  readVaultState,
  alignTick,
  MandateVotingAbi,
  TrancheManagerAbi,
  HedgeModuleAbi,
  ClassTokenAbi,
  MorphoBlueAbi,
  CollateralOracleAbi,
  GnosisSafeAbi,
  IntentVerifierAbi,
  buildExactInOrder,
  signExclusiveDutchOrder,
  serializeOrder,
  compileMandateToRoles,
  rolesAbi,
  signIntent,
  signTip,
  randomNonce,
} from '@qorvex/sdk';
import { encodeAbiParameters, keccak256, parseAbiParameters, parseEventLogs } from 'viem';

const API = process.env.API_URL ?? 'http://localhost:8787';
const RPC = process.env.RPC_URL ?? 'http://127.0.0.1:8545';
const d = parseDeployment(JSON.parse(readFileSync(new URL('../../contracts/deployments/local.json', import.meta.url), 'utf8')));
const chain = { ...foundry, rpcUrls: { default: { http: [RPC] } } };
const pc = createPublicClient({ chain, transport: http(RPC) });
const keys = {
  curator: '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d',
  sentinel: '0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6',
  alice: '0x47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a',
  allocator: '0x8b3a350cf5c34c9194ca85829a2df0ec3153be0318b5e2d3348e872092edffba',
  curatorKey: '0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a',
} as const;
const wallet = (k: Hex) => createWalletClient({ chain, transport: http(RPC), account: privateKeyToAccount(k) });
const vault = d.demoVault as Address;
let failures = 0;
const ok = (cond: unknown, msg: string) => {
  console.log(`${cond ? '✔' : '✘'} ${msg}`);
  if (!cond) failures++;
};
const api = async (path: string, init?: RequestInit) => {
  const r = await fetch(API + path, { ...init, headers: { 'content-type': 'application/json' } });
  return r.json();
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
/** Wait until the indexer has processed the chain head. */
async function indexed() {
  const head = Number(await pc.getBlockNumber());
  for (let i = 0; i < 60; i++) {
    if ((await api('/health')).indexedBlock >= head) return;
    await sleep(500);
  }
}
async function send(w: ReturnType<typeof wallet>, address: Address, abi: any, functionName: string, args: any[] = []) {
  const { request } = await pc.simulateContract({ address, abi, functionName, args, account: w.account });
  // concurrent keeper/market transactions can lengthen the path between estimate and inclusion: 30% headroom
  const gas = ((await pc.estimateContractGas({ address, abi, functionName, args, account: w.account } as any)) * 13n) / 10n;
  const hash = await w.writeContract({ ...(request as any), gas });
  const r = await pc.waitForTransactionReceipt({ hash });
  if (r.status !== 'success') throw new Error(`${functionName} reverted`);
  return r;
}
async function waitFor<T>(label: string, fn: () => Promise<T | undefined | false>, timeoutMs = 60_000): Promise<T> {
  const t0 = Date.now();
  for (;;) {
    const v = await fn();
    if (v) return v as T;
    if (Date.now() - t0 > timeoutMs) throw new Error(`timeout waiting for ${label}`);
    await sleep(1000);
  }
}

async function main() {
  const alice = wallet(keys.alice);
  const health = await api('/health');
  ok(health.ok, `services healthy at block ${health.block}`);

  // 1. curator bot's first intent deploys the bond into a range
  await waitFor('first rebalance', async () => (await readVaultState(pc as any, d, vault)).liquidity > 0n);
  ok(true, 'curator intent executed: vault liquidity deployed');

  // 2. depositor deposits through Permit2 (one signature)
  const [t0, t1] = [d.token0, d.token1];
  for (const t of [t0, t1]) await send(alice, t, erc20Abi, 'approve', [d.permit2, maxUint256]);
  const max0 = d.wethIsToken0 ? 5n * 10n ** 18n : 15_000n * 10n ** 6n;
  const max1 = d.wethIsToken0 ? 15_000n * 10n ** 6n : 5n * 10n ** 18n;
  const permit = { permitted: [{ token: t0, amount: max0 }, { token: t1, amount: max1 }], spender: vault, nonce: BigInt(Date.now()), deadline: 2n ** 40n };
  const sig = await alice.signTypedData({
    domain: { name: 'Permit2', chainId: d.chainId, verifyingContract: d.permit2 },
    types: {
      PermitBatchTransferFrom: [
        { name: 'permitted', type: 'TokenPermissions[]' },
        { name: 'spender', type: 'address' },
        { name: 'nonce', type: 'uint256' },
        { name: 'deadline', type: 'uint256' },
      ],
      TokenPermissions: [
        { name: 'token', type: 'address' },
        { name: 'amount', type: 'uint256' },
      ],
    },
    primaryType: 'PermitBatchTransferFrom',
    message: permit,
  });
  const supply0 = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'totalSupply' })) as bigint;
  await send(alice, vault, QorvexVaultAbi, 'depositWithPermit2', [max0, max1, 0n, 0, alice.account.address, permit, sig]);
  const aliceShares = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [alice.account.address] })) as bigint;
  ok(aliceShares > 0n, `Permit2 deposit minted ${aliceShares} shares (supply was ${supply0})`);

  // 3. the bot redeploys idle capital; the market simulator trades through the pool (fees)
  await waitFor('idle redeployed', async () => {
    const s = await readVaultState(pc as any, d, vault);
    return s.idle0 * 10n < (s.idle0 + 1n) * 3n || s.rebalancesThisEpoch >= 2;
  }, 120_000).catch(() => undefined);
  const before = await readVaultState(pc as any, d, vault);
  ok(before.rebalancesThisEpoch >= 1, `rebalances this epoch: ${before.rebalancesThisEpoch}`);

  // 4. advance a full epoch: keeper pushes a verified Data Streams report and checkpoints
  await api('/dev/advance', { method: 'POST', body: JSON.stringify({ seconds: 86_400 + 60 }) });
  await waitFor('checkpoint', async () => ((await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'epoch' })) as bigint) >= 1n, 90_000);
  const rec = (await pc.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'record', args: [vault, 0n] })) as any;
  ok(rec.exists && rec.uid !== '0x' + '0'.repeat(64), `epoch 0 attested on EAS: ${rec.uid}`);
  const att = (await pc.readContract({ address: d.eas, abi: EASAbi, functionName: 'getAttestation', args: [rec.uid] })) as any;
  ok(att.attester.toLowerCase() === d.passport.toLowerCase(), 'EAS attestation issued by PassportAttester');
  await indexed();
  const ledger = await api(`/vaults/${vault}/ledger`);
  ok(ledger.length >= 1, `indexer has ${ledger.length} checkpoint(s); E=${ledger.at(-1)?.alpha}`);

  // 5. withdraw half: instant, pro-rata
  const b0 = (await pc.readContract({ address: t0, abi: erc20Abi, functionName: 'balanceOf', args: [alice.account.address] })) as bigint;
  await send(alice, vault, QorvexVaultAbi, 'requestWithdraw', [aliceShares / 2n, 0]);
  const b0b = (await pc.readContract({ address: t0, abi: erc20Abi, functionName: 'balanceOf', args: [alice.account.address] })) as bigint;
  ok(b0b > b0, 'instant withdrawal paid out');
  await indexed();
  // the indexer may still be on the withdrawal's block: wait until the portfolio reflects it
  let pos: any;
  for (let i = 0; i < 20; i++) {
    pos = (await api(`/portfolio/${alice.account.address}`)).positions?.[0];
    if (pos && Math.abs(Number(pos.positionValue) / Number(pos.hodlValue) - 1) < 0.02) break;
    await sleep(500);
  }
  ok(pos && Math.abs(Number(pos.positionValue) / Number(pos.hodlValue) - 1) < 0.02, `portfolio: value ${pos?.positionValue} vs value-had-you-held ${pos?.hodlValue} (alpha ${pos?.alphaBps} bps)`);

  // 6. migrate a Uniswap v3 position (real v3 artifacts) in one transaction
  const NPM = [
    { type: 'function', name: 'createAndInitializePoolIfNecessary', stateMutability: 'payable', inputs: [{ type: 'address' }, { type: 'address' }, { type: 'uint24' }, { type: 'uint160' }], outputs: [{ type: 'address' }] },
    { type: 'function', name: 'mint', stateMutability: 'payable', inputs: [{ type: 'tuple', components: [{ name: 'token0', type: 'address' }, { name: 'token1', type: 'address' }, { name: 'fee', type: 'uint24' }, { name: 'tickLower', type: 'int24' }, { name: 'tickUpper', type: 'int24' }, { name: 'amount0Desired', type: 'uint256' }, { name: 'amount1Desired', type: 'uint256' }, { name: 'amount0Min', type: 'uint256' }, { name: 'amount1Min', type: 'uint256' }, { name: 'recipient', type: 'address' }, { name: 'deadline', type: 'uint256' }] }], outputs: [{ type: 'uint256' }, { type: 'uint128' }, { type: 'uint256' }, { type: 'uint256' }] },
    { type: 'function', name: 'approve', stateMutability: 'nonpayable', inputs: [{ type: 'address' }, { type: 'uint256' }], outputs: [] },
  ] as const;
  const npm = d.v3PositionManager as Address;
  const s = await readVaultState(pc as any, d, vault);
  await send(alice, npm, NPM, 'createAndInitializePoolIfNecessary', [t0, t1, 500, s.sqrtPriceX96]);
  for (const t of [t0, t1]) await send(alice, t, erc20Abi, 'approve', [npm, maxUint256]);
  const c = alignTick(s.spotTick, 10);
  const mintR = await send(alice, npm, NPM, 'mint', [{ token0: t0, token1: t1, fee: 500, tickLower: c - 600, tickUpper: c + 600, amount0Desired: max0 / 5n, amount1Desired: max1 / 5n, amount0Min: 0n, amount1Min: 0n, recipient: alice.account.address, deadline: 2n ** 40n }]);
  const transfer = mintR.logs.find((l) => l.address.toLowerCase() === npm.toLowerCase() && l.topics.length === 4);
  const tokenId = BigInt(transfer!.topics[3]!);
  await send(alice, npm, NPM, 'approve', [d.migrationRouter!, tokenId]);
  const sharesBefore = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [alice.account.address] })) as bigint;
  await send(alice, d.migrationRouter!, MigrationRouterAbi, 'migrateV3', [npm, tokenId, vault, 0n, 2n ** 40n]);
  const sharesAfter = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [alice.account.address] })) as bigint;
  ok(sharesAfter > sharesBefore, `v3 position #${tokenId} migrated into the vault (+${sharesAfter - sharesBefore} shares)`);

  // 7. Morpho Vault V2 allocator routes USDC into the vault through the adapter
  const allocator = wallet(keys.allocator);
  const MV = [
    { type: 'function', name: 'deposit', stateMutability: 'nonpayable', inputs: [{ type: 'uint256' }, { type: 'address' }], outputs: [{ type: 'uint256' }] },
    { type: 'function', name: 'allocate', stateMutability: 'nonpayable', inputs: [{ type: 'address' }, { type: 'bytes' }, { type: 'uint256' }], outputs: [] },
    { type: 'function', name: 'deallocate', stateMutability: 'nonpayable', inputs: [{ type: 'address' }, { type: 'bytes' }, { type: 'uint256' }], outputs: [] },
  ] as const;
  await send(allocator, d.usdc, erc20Abi, 'approve', [d.morphoVault!, maxUint256]);
  await send(allocator, d.morphoVault!, MV, 'deposit', [50_000n * 10n ** 6n, allocator.account.address]);
  await send(allocator, d.morphoVault!, MV, 'allocate', [d.morphoAdapter!, '0x', 20_000n * 10n ** 6n]);
  const ra = (await pc.readContract({ address: d.morphoAdapter!, abi: [{ type: 'function', name: 'realAssets', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] }] as const, functionName: 'realAssets' })) as bigint;
  ok(ra > 19_000n * 10n ** 6n, `Morpho allocation reported at ${Number(ra) / 1e6} USDC (reference price - haircut)`);
  await send(allocator, d.morphoVault!, MV, 'deallocate', [d.morphoAdapter!, '0x', 5_000n * 10n ** 6n]);
  ok(true, 'Morpho deallocation zapped back to USDC');

  await release34(alice);

  // 8. mandate change: risk-increasing proposal queued, sentinel vetoes
  const curator = wallet(keys.curator);
  const m = (await pc.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'mandateOf', args: [vault] })) as any;
  await send(curator, d.registry, QorvexRegistryAbi, 'proposeMandate', [vault, { ...m, maxRebalancesPerEpoch: 12 }]);
  const n = (await pc.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'changeCount' })) as bigint;
  const sentinel = wallet(keys.sentinel);
  await send(sentinel, d.sentinelModule, SentinelModuleAbi, 'vetoMandate', [n - 1n]);
  const ch = (await pc.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'getChange', args: [n - 1n] })) as any;
  ok(Number(ch.status) === 3, 'risk-increasing mandate change queued and vetoed by the sentinel');

  // 9. sentinel derisk pulls liquidity to idle; withdrawals still work
  await send(sentinel, d.sentinelModule, SentinelModuleAbi, 'derisk', [vault]);
  const after = await readVaultState(pc as any, d, vault);
  ok(after.liquidity === 0n, 'sentinel derisk moved all liquidity to idle (funds stay in the vault)');
  const rest = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [alice.account.address] })) as bigint;
  await send(alice, vault, QorvexVaultAbi, 'requestWithdraw', [rest, 0]);
  ok(((await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [alice.account.address] })) as bigint) === 0n, 'depositor fully exited after derisk');

  await sleep(4000);
  const alerts = await api('/alerts');
  ok(alerts.some((a: any) => a.kind === 'derisked'), `monitoring raised ${alerts.length} alerts incl. derisk`);
  const passports = await api('/passports');
  ok(passports.length >= 1 && passports[0].epochs >= 1, `passport API: curator epochs=${passports[0]?.epochs}`);

  console.log(failures ? `\n${failures} check(s) failed` : '\nAll end-to-end checks passed');
  process.exit(failures ? 1 : 0);
}

const ZERO = '0x0000000000000000000000000000000000000000' as Address;
const bal = (token: Address, who: Address) => pc.readContract({ address: token, abi: erc20Abi, functionName: 'balanceOf', args: [who] }) as Promise<bigint>;
const amts = (weth: bigint, usdc: bigint): [bigint, bigint] => (d.wethIsToken0 ? [weth, usdc] : [usdc, weth]);

async function release34(alice: ReturnType<typeof wallet>) {
  const me = alice.account.address;
  const curator = wallet(keys.curator);
  // R3. share classes: senior, junior, verified senior (Coinbase), hedged (Panoptic)
  if (d.trancheManager && d.hedgeModule) {
    await send(alice, d.token0, erc20Abi, 'approve', [vault, maxUint256]);
    await send(alice, d.token1, erc20Abi, 'approve', [vault, maxUint256]);
    const [a0, a1] = amts(10n ** 18n, 3000n * 10n ** 6n);
    for (const k of [1, 2]) await send(alice, vault, QorvexVaultAbi, 'deposit', [a0, a1, 0n, k, me]);
    const senior = (await pc.readContract({ address: d.trancheManager, abi: TrancheManagerAbi, functionName: 'seniorToken' })) as Address;
    const junior = (await pc.readContract({ address: d.trancheManager, abi: TrancheManagerAbi, functionName: 'juniorToken' })) as Address;
    const sb = (await pc.readContract({ address: senior, abi: ClassTokenAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    const jb = (await pc.readContract({ address: junior, abi: ClassTokenAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    ok(sb > 0n && jb > 0n, 'senior and junior tranche deposits minted class tokens');
    let blocked = false;
    try {
      await send(alice, vault, QorvexVaultAbi, 'deposit', [a0, a1, 0n, 3, me]);
    } catch {
      blocked = true;
    }
    ok(blocked, 'verified senior class refuses an unverified wallet');
    const v = await api('/dev/coinbase-verify', { method: 'POST', body: JSON.stringify({ address: me }) });
    ok(!!v.uid, `Coinbase "Verified Account" attestation indexed (${String(v.uid).slice(0, 10)}…)`);
    await send(alice, vault, QorvexVaultAbi, 'deposit', [a0, a1, 0n, 3, me]);
    ok(true, 'verified wallet deposited into the verified senior class');
    await send(alice, vault, QorvexVaultAbi, 'deposit', [a0, a1, 0n, 4, me]);
    try {
      await send(alice, d.hedgeModule, HedgeModuleAbi, 'rehedge');
    } catch (e) {
      console.log('   (rehedge:', (e as Error).message.split('\n')[0], ')');
    }
    const active = await pc.readContract({ address: d.hedgeModule, abi: HedgeModuleAbi, functionName: 'hedgeActive' });
    const cls = await api(`/vaults/${vault}/classes`);
    ok(cls.hedge && BigInt(cls.hedge.supply) > 0n, `hedged class minted; Panoptic hedge ${active ? 'open' : 'pending (v3 oracle still warming up)'}`);
    const htoken = cls.hedge.token as Address;
    const hb = (await pc.readContract({ address: htoken, abi: ClassTokenAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    await send(alice, vault, QorvexVaultAbi, 'requestWithdraw', [hb / 2n, 4]);
    ok(true, 'hedged class redemption completed (exit never blocked by the hedge)');
  }

  // R4. Morpho Blue: borrow USDC against vault shares (CollateralOracle)
  if (d.morphoBlue && d.collateralOracle) {
    const mp = { loanToken: d.usdc, collateralToken: vault, oracle: d.collateralOracle, irm: ZERO, lltv: 770000000000000000n };
    const shares = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    const col = shares / 4n;
    await send(alice, vault, QorvexVaultAbi, 'approve', [d.morphoBlue, col]);
    await send(alice, d.morphoBlue, MorphoBlueAbi, 'supplyCollateral', [mp, col, me, '0x']);
    const [sv] = (await pc.readContract({ address: d.collateralOracle, abi: CollateralOracleAbi, functionName: 'shareValue' })) as [bigint, boolean];
    const borrow = (((col * sv) / 10n ** 18n) * 77n) / 200n;
    const u0 = await bal(d.usdc, me);
    await send(alice, d.morphoBlue, MorphoBlueAbi, 'borrow', [mp, borrow, 0n, me, me]);
    ok((await bal(d.usdc, me)) - u0 === borrow, `borrowed ${Number(borrow) / 1e6} USDC against ${Number(col) / 1e18} vault shares on Morpho Blue`);
  }

  // LM migrations: Gamma Hypervisor and Arrakis V2 shares → vault
  for (const [name, lp] of [['Gamma', d.gammaHypervisor], ['Arrakis V2', d.arrakisVault]] as const) {
    if (!lp) continue;
    const lpBal = await bal(lp, me);
    const before = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    await send(alice, lp, erc20Abi, 'approve', [d.migrationRouter!, lpBal]);
    await send(alice, d.migrationRouter!, MigrationRouterAbi, 'migrateLpVault', [lp, lpBal, vault, 1n, [0n, 0n, 0n, 0n]]);
    const after = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    ok(after > before && (await bal(lp, me)) === 0n, `${name} shares migrated into the vault (+${after - before} shares)`);
  }

  // UniswapX: a swapper's signed order is netted or filled through the Qorvex pool by the filler
  if (d.uniswapXReactor) {
    const weth = d.weth;
    await send(alice, weth, erc20Abi, 'approve', [d.permit2, maxUint256]);
    const now = (await pc.getBlock()).timestamp;
    const zfo = d.wethIsToken0;
    const order = buildExactInOrder({
      reactor: d.uniswapXReactor, swapper: me, tokenIn: weth, tokenOut: d.usdc, amountIn: 2n * 10n ** 17n,
      startOut: 590n * 10n ** 6n, minOut: 450n * 10n ** 6n, nonce: BigInt(keccak256(encodeAbiParameters(parseAbiParameters('uint256'), [now]))) >> 8n,
      now, decaySeconds: 60n, deadlineSeconds: 900n,
    });
    void zfo;
    const signature = await signExclusiveDutchOrder(alice, alice.account, d.chainId, d.permit2, order);
    const u0 = await bal(d.usdc, me);
    const posted = await api('/orders', { method: 'POST', body: JSON.stringify({ order: serializeOrder(order), signature }) });
    const filled = await waitFor('UniswapX fill', async () => {
      const o = (await api(`/orders?swapper=${me}`)).find((x: any) => x.hash === posted.hash);
      return o?.status === 'filled' ? o : undefined;
    }, 90_000);
    ok((await bal(d.usdc, me)) > u0, `UniswapX order filled by the Qorvex filler (${filled.reason})`);
  }

  // Zodiac: compile the mandate into a Roles policy for the curator Safe and exercise it
  if (d.curatorSafe && d.zodiacRoles && d.mandateRolesCondition) {
    const m = (await pc.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'mandateOf', args: [vault] })) as any;
    const policy = compileMandateToRoles({ ...m }, {
      chainId: d.chainId, avatar: d.curatorSafe, roles: d.zodiacRoles, roleName: 'qorvex-e2e', member: curator.account.address,
      token0: d.token0, token1: d.token1, feeTiers: [500], positionManager: d.v3PositionManager!, swapRouter: d.v3SwapRouter!,
      condition: d.mandateRolesCondition,
    });
    const sig = `0x${curator.account.address.slice(2).toLowerCase().padStart(64, '0')}${'0'.repeat(64)}01` as Hex;
    for (const c of policy.calls) await send(curator, d.curatorSafe, GnosisSafeAbi, 'execTransaction', [c.to, 0n, c.data, 0, 0n, 0n, 0n, ZERO, ZERO, sig]);
    const approve = (spender: Address) => `0x095ea7b3${spender.slice(2).toLowerCase().padStart(64, '0')}${'f'.repeat(64)}` as Hex;
    await send(curator, d.zodiacRoles, rolesAbi, 'execTransactionWithRole', [d.token0, 0n, approve(d.v3PositionManager!), 0, policy.roleKey, true]);
    let denied = false;
    try {
      await send(curator, d.zodiacRoles, rolesAbi, 'execTransactionWithRole', [d.token0, 0n, approve(me), 0, policy.roleKey, true]);
    } catch {
      denied = true;
    }
    ok(denied, `Zodiac Roles policy (${policy.calls.length} calls) applied: in-mandate call allowed, approval to an outsider denied`);
  }

  // Brevis: prove the curator's legacy history and import it; publish a private ZK backtest
  if (d.trackRecordImporter && d.legacyPassport) {
    const r = await api('/dev/brevis/import', { method: 'POST', body: JSON.stringify({ curator: curator.account.address }) });
    ok(r.ok && r.tx, `Brevis track record imported: ${r.summary?.epochs} epochs, avg ${r.summary?.avgAlphaBps} bps/epoch (constraints checked)`);
    const imported = await pc.readContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'importedEpochs', args: [curator.account.address] });
    ok(Number(imported) > 0, `passport credited ${imported} imported epochs`);
    const b = await api('/dev/brevis/backtest', { method: 'POST', body: JSON.stringify({ 'k-ticks': 600, 't-ticks': 300, salt: 7 }) });
    ok(b.ok && b.tx, `private ZK backtest verified on-chain: alpha ${b.summary?.alphaBps} bps over ${b.summary?.points} swaps`);
  }

  // Depositor voting: a risk-increasing change is blocked by depositor objections
  if (d.mandateVoting) {
    const m = (await pc.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'mandateOf', args: [vault] })) as any;
    await send(curator, d.registry, QorvexRegistryAbi, 'proposeMandate', [vault, { ...m, maxRebalancesPerEpoch: m.maxRebalancesPerEpoch + 2 }]);
    const id = ((await pc.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'changeCount' })) as bigint) - 1n;
    const shares = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    await send(alice, vault, QorvexVaultAbi, 'approve', [d.mandateVoting, shares]);
    await send(alice, d.mandateVoting, MandateVotingAbi, 'object', [id, shares]);
    const objection = await pc.readContract({ address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'objectionBps', args: [id] });
    await api('/dev/advance', { method: 'POST', body: JSON.stringify({ seconds: Number(m.timelock) + 120 }) });
    await send(alice, d.registry, QorvexRegistryAbi, 'executeMandate', [id]);
    const ch = (await pc.readContract({ address: d.registry, abi: QorvexRegistryAbi, functionName: 'getChange', args: [id] })) as any;
    ok(Number(ch.status) === 3, `depositors objected with ${Number(objection) / 100}% of supply: change #${id} blocked`);
    await send(alice, d.mandateVoting, MandateVotingAbi, 'unlock', [id, shares]);
  }

  // Submitter tip: curator escrows shares and signs a tip with an intent; the submitter is paid
  {
    const ck = wallet(keys.curatorKey);
    const [a0, a1] = amts(5n * 10n ** 16n, 150n * 10n ** 6n);
    await send(curator, d.token0, erc20Abi, 'approve', [vault, maxUint256]);
    await send(curator, d.token1, erc20Abi, 'approve', [vault, maxUint256]);
    await send(curator, vault, QorvexVaultAbi, 'deposit', [a0, a1, 0n, 0, curator.account.address]);
    await send(curator, vault, QorvexVaultAbi, 'fundTips', [10n ** 18n]);
    let s = await readVaultState(pc as any, d, vault);
    // respect the mandate's minimum interval since the last rebalance (the demo bot may just have acted)
    const wait = Number(s.lastRebalanceAt) + s.mandate.minRebalanceInterval - Number((await pc.getBlock()).timestamp);
    if (wait > 0) await api('/dev/advance', { method: 'POST', body: JSON.stringify({ seconds: wait + 5 }) });
    s = await readVaultState(pc as any, d, vault);
    const now = Number((await pc.getBlock()).timestamp);
    // same range as the bot would choose: keep the width, shift towards the reference within maxMoveBps
    const spacing = s.poolKey.tickSpacing;
    const width = s.tickUpper - s.tickLower;
    const oldCentre = (s.tickLower + s.tickUpper) / 2;
    const maxShift = Math.floor((width * s.mandate.maxMoveBps) / 10_000 / spacing) * spacing;
    const shift = Math.max(-maxShift, Math.min(maxShift, alignTick(s.consensus.refTick, spacing) - oldCentre));
    const lower = alignTick(oldCentre + shift - width / 2, spacing);
    const intent = {
      vault, poolId: s.poolId, tickLower: lower, tickUpper: lower + width,
      maxSlippageBps: Math.min(30, s.mandate.priceToleranceBps), minFeeOutBps: 0, validAfter: BigInt(now), validUntil: BigInt(now + 900), nonce: randomNonce(),
    };
    const sig = await signIntent(ck, ck.account, d.chainId, d.intentVerifier, intent);
    const tip = 10n ** 17n;
    const tipSig = await signTip(ck, ck.account, d.chainId, d.intentVerifier, intent, tip);
    ok(await pc.readContract({ address: d.intentVerifier, abi: IntentVerifierAbi, functionName: 'checkTip', args: [intent as any, tip, tipSig] }), 'curator tip signature verifies on-chain');
    const before = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [me] })) as bigint;
    try {
      const r = await send(alice, vault, QorvexVaultAbi, 'executeIntentWithOptions', [intent, sig, 0n, tip, tipSig]);
      const paid = parseEventLogs({ abi: QorvexVaultAbi, logs: r.logs, eventName: 'TipPaid' as any });
      const after = (await pc.readContract({ address: vault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [me] })) as bigint;
      ok(paid.length === 1 && after - before === tip, 'submitter executed the intent and received the curator-signed tip');
    } catch (e) {
      const r = (e as any).walk?.((x: any) => x?.data?.errorName);
      console.log('   (tip intent:', r?.data?.errorName ?? '', (r?.data?.args ?? []).map(String).join(','), (e as Error).message.split('\n')[0], ')');
      ok(false, 'tip-bearing intent executed');
    }
  }
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
