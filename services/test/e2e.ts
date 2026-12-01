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
} from '@qorvex/sdk';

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
  const hash = await w.writeContract(request as any);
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
  const pf = await api(`/portfolio/${alice.account.address}`);
  const pos = pf.positions?.[0];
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

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
