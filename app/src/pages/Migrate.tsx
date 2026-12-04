import { useState } from 'react';
import { useAccount, useReadContract } from 'wagmi';
import { erc20Abi, type Address } from 'viem';
import { MigrationRouterAbi, getSqrtPriceAtTick, amountsForLiquidity, value, alignTick, parseUnits } from '@qorvex/sdk';
import { useDeployment, useVaults } from '../lib/hooks';
import { alpha, bps, ethUsdFromTick, fmt, pair, usd } from '../lib/format';
import { TierBadge, useTx } from '../components/ui';

export const NPM_ABI = [
  {
    type: 'function',
    name: 'positions',
    stateMutability: 'view',
    inputs: [{ name: 'tokenId', type: 'uint256' }],
    outputs: [
      { name: 'nonce', type: 'uint96' },
      { name: 'operator', type: 'address' },
      { name: 'token0', type: 'address' },
      { name: 'token1', type: 'address' },
      { name: 'fee', type: 'uint24' },
      { name: 'tickLower', type: 'int24' },
      { name: 'tickUpper', type: 'int24' },
      { name: 'liquidity', type: 'uint128' },
      { name: 'feeGrowthInside0LastX128', type: 'uint256' },
      { name: 'feeGrowthInside1LastX128', type: 'uint256' },
      { name: 'tokensOwed0', type: 'uint128' },
      { name: 'tokensOwed1', type: 'uint128' },
    ],
  },
  { type: 'function', name: 'ownerOf', stateMutability: 'view', inputs: [{ name: 'id', type: 'uint256' }], outputs: [{ type: 'address' }] },
  { type: 'function', name: 'approve', stateMutability: 'nonpayable', inputs: [{ name: 'to', type: 'address' }, { name: 'id', type: 'uint256' }], outputs: [] },
  { type: 'function', name: 'balanceOf', stateMutability: 'view', inputs: [{ name: 'o', type: 'address' }], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'tokenOfOwnerByIndex', stateMutability: 'view', inputs: [{ name: 'o', type: 'address' }, { name: 'i', type: 'uint256' }], outputs: [{ type: 'uint256' }] },
  {
    type: 'function',
    name: 'createAndInitializePoolIfNecessary',
    stateMutability: 'payable',
    inputs: [{ name: 'token0', type: 'address' }, { name: 'token1', type: 'address' }, { name: 'fee', type: 'uint24' }, { name: 'sqrtPriceX96', type: 'uint160' }],
    outputs: [{ type: 'address' }],
  },
  {
    type: 'function',
    name: 'mint',
    stateMutability: 'payable',
    inputs: [
      {
        name: 'params',
        type: 'tuple',
        components: [
          { name: 'token0', type: 'address' },
          { name: 'token1', type: 'address' },
          { name: 'fee', type: 'uint24' },
          { name: 'tickLower', type: 'int24' },
          { name: 'tickUpper', type: 'int24' },
          { name: 'amount0Desired', type: 'uint256' },
          { name: 'amount1Desired', type: 'uint256' },
          { name: 'amount0Min', type: 'uint256' },
          { name: 'amount1Min', type: 'uint256' },
          { name: 'recipient', type: 'address' },
          { name: 'deadline', type: 'uint256' },
        ],
      },
    ],
    outputs: [{ type: 'uint256' }, { type: 'uint128' }, { type: 'uint256' }, { type: 'uint256' }],
  },
] as const;

type Source = 'v3' | 'aerodrome' | 'v4' | 'gamma' | 'arrakis';

const ERC20_LP = [
  { type: 'function', name: 'balanceOf', stateMutability: 'view', inputs: [{ name: 'o', type: 'address' }], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'approve', stateMutability: 'nonpayable', inputs: [{ name: 's', type: 'address' }, { name: 'a', type: 'uint256' }], outputs: [{ type: 'bool' }] },
  { type: 'function', name: 'totalSupply', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
] as const;

export function Migrate() {
  const d = useDeployment();
  const [src, setSrc] = useState<Source>('v3');
  const [aeroNpm, setAeroNpm] = useState('');
  return (
    <>
      <h1>Migrate an existing position</h1>
      <p className="sub">Move a Uniswap v3, v4, Aerodrome Slipstream, Gamma or Arrakis position into a Qorvex vault in one transaction. Fees are claimed, the position closed and deposited; your HODL benchmark starts from the tokens actually migrated.</p>
      <div className="tabs" style={{ marginTop: 16 }}>
        <button className={src === 'v3' ? 'on' : ''} onClick={() => setSrc('v3')}>Uniswap v3</button>
        <button className={src === 'v4' ? 'on' : ''} onClick={() => setSrc('v4')}>Uniswap v4</button>
        <button className={src === 'aerodrome' ? 'on' : ''} onClick={() => setSrc('aerodrome')}>Aerodrome Slipstream</button>
        <button className={src === 'gamma' ? 'on' : ''} onClick={() => setSrc('gamma')}>Gamma vault</button>
        <button className={src === 'arrakis' ? 'on' : ''} onClick={() => setSrc('arrakis')}>Arrakis V2 vault</button>
      </div>
      {src === 'v3' && <NftMigrate npm={d.v3PositionManager as Address | undefined} label="Uniswap v3" />}
      {src === 'aerodrome' && (
        <>
          <div className="card" style={{ marginTop: 12 }}>
            <label className="muted">Slipstream NonfungiblePositionManager (allowlisted by governance; Base: verify against Aerodrome’s docs)</label>
            <input placeholder="0x… position manager" value={aeroNpm} onChange={(e) => setAeroNpm(e.target.value)} />
            <span className="hint">Staked positions: withdraw from the gauge first (pays out AERO).</span>
          </div>
          {/^0x[0-9a-fA-F]{40}$/.test(aeroNpm) && <NftMigrate npm={aeroNpm as Address} label="Slipstream" />}
        </>
      )}
      {src === 'v4' && <V4Migrate />}
      {src === 'gamma' && <LpVaultMigrate kind="Gamma" lpVault={d.gammaHypervisor} />}
      {src === 'arrakis' && <LpVaultMigrate kind="Arrakis V2" lpVault={d.arrakisVault} />}
    </>
  );
}

function TargetVault({ vault, setVault }: { vault: string; setVault: (s: string) => void }) {
  const { data: vaults } = useVaults();
  const target = vaults?.find((v) => v.address === (vault || vaults?.[0]?.address));
  return (
    <>
      <select value={vault} onChange={(e) => setVault(e.target.value)}>
        {vaults?.map((v) => <option key={v.address} value={v.address}>{v.name}</option>)}
      </select>
      {target && (
        <div className="kv" style={{ marginTop: 12 }}>
          <div className="k">Passport</div><div className="v"><TierBadge tier={target.tier} /></div>
          <div className="k">Alpha since inception</div><div className="v">{bps(target.alphaBps.inception)} (E {alpha(target.alphaIndex)})</div>
          <div className="k">Fee</div><div className="v">{target.mandate.performanceFeeBps / 100}% of alpha only</div>
        </div>
      )}
    </>
  );
}

function V4Migrate() {
  const d = useDeployment();
  const { address } = useAccount();
  const { data: vaults } = useVaults();
  const { run, busy } = useTx();
  const [tokenId, setTokenId] = useState('');
  const [vault, setVault] = useState('');
  const posm = d.positionManager as Address | undefined;
  const target = vaults?.find((v) => v.address === (vault || vaults?.[0]?.address));
  const owner = useReadContract({ address: posm, abi: NPM_ABI, functionName: 'ownerOf', args: [BigInt(tokenId || '0')], query: { enabled: !!posm && !!tokenId } });
  const mine = owner.data && address && (owner.data as string).toLowerCase() === address.toLowerCase();
  return (
    <div className="grid g2" style={{ marginTop: 16 }}>
      <div className="card">
        <h2>1 · Your v4 position</h2>
        <label>PositionManager token id</label>
        <input placeholder="token id" value={tokenId} onChange={(e) => setTokenId(e.target.value)} />
        <p className="muted">{tokenId ? (mine ? 'You own this position.' : owner.data ? `Owned by ${owner.data}` : 'Unknown id') : 'ERC-20 pairs matching the vault (native ETH positions are not supported).'}</p>
      </div>
      <div className="card">
        <h2>2 · Target vault</h2>
        <TargetVault vault={vault} setVault={setVault} />
        <button
          className="btn primary"
          style={{ marginTop: 16 }}
          disabled={!mine || busy || !target}
          onClick={async () => {
            await run('Approve position', { address: posm!, abi: NPM_ABI, functionName: 'approve', args: [d.migrationRouter!, BigInt(tokenId)] });
            await run('Migrate v4 position', { address: d.migrationRouter!, abi: MigrationRouterAbi, functionName: 'migrateV4', args: [BigInt(tokenId), target!.address, 0n, BigInt(Math.floor(Date.now() / 1000) + 3600)] });
          }}
        >
          Migrate in one transaction
        </button>
      </div>
    </div>
  );
}

function LpVaultMigrate({ kind, lpVault }: { kind: string; lpVault?: Address }) {
  const { address } = useAccount();
  const d = useDeployment();
  const { data: vaults } = useVaults();
  const { run, busy } = useTx();
  const [addr, setAddr] = useState<string>(lpVault ?? '');
  const [amt, setAmt] = useState('');
  const [vault, setVault] = useState('');
  const lv = (/^0x[0-9a-fA-F]{40}$/.test(addr) ? addr : undefined) as Address | undefined;
  const bal = useReadContract({ address: lv, abi: ERC20_LP, functionName: 'balanceOf', args: [address!], query: { enabled: !!lv && !!address, refetchInterval: 5000 } });
  const supply = useReadContract({ address: lv, abi: ERC20_LP, functionName: 'totalSupply', query: { enabled: !!lv } });
  const target = vaults?.find((v) => v.address === (vault || vaults?.[0]?.address));
  const b = (bal.data as bigint | undefined) ?? 0n;
  return (
    <div className="grid g2" style={{ marginTop: 16 }}>
      <div className="card">
        <h2>1 · Your {kind} shares</h2>
        <label className="muted">{kind} vault (allowlisted in the migration router)</label>
        <input value={addr} onChange={(e) => setAddr(e.target.value)} placeholder="0x…" />
        <div className="kv" style={{ marginTop: 10 }}>
          <div className="k">Your shares</div><div className="v">{fmt(b, 18, 6)}</div>
          <div className="k">Vault supply</div><div className="v">{fmt((supply.data as bigint | undefined) ?? 0n, 18, 4)}</div>
        </div>
        <input style={{ marginTop: 8 }} placeholder="shares to migrate" value={amt} onChange={(e) => setAmt(e.target.value)} />
        <button className="btn sm" style={{ marginTop: 6 }} onClick={() => setAmt(fmt(b, 18, 18).replace(/,/g, ''))}>max</button>
        <p className="muted" style={{ fontSize: 12 }}>The router redeems your {kind} shares for the underlying tokens (pro-rata of every range the manager holds) and deposits them, so the off-chain operator never touches your funds again.</p>
      </div>
      <div className="card">
        <h2>2 · Target vault</h2>
        <TargetVault vault={vault} setVault={setVault} />
        <button
          className="btn primary"
          style={{ marginTop: 16 }}
          disabled={!lv || !address || busy || !amt || !target}
          onClick={async () => {
            const shares = parseUnits(amt, 18);
            await run(`Approve ${kind} shares`, { address: lv!, abi: ERC20_LP, functionName: 'approve', args: [d.migrationRouter!, shares] });
            await run(`Migrate from ${kind}`, { address: d.migrationRouter!, abi: MigrationRouterAbi, functionName: 'migrateLpVault', args: [lv!, shares, target!.address, 0n, [0n, 0n, 0n, 0n]] });
          }}
        >
          Migrate in one transaction
        </button>
      </div>
    </div>
  );
}

function NftMigrate({ npm, label }: { npm?: Address; label: string }) {
  const d = useDeployment();
  const p = pair(d);
  const { address } = useAccount();
  const { data: vaults } = useVaults();
  const { run, busy } = useTx();
  const [tokenId, setTokenId] = useState('');
  const [vault, setVault] = useState<string>('');
  const target = vaults?.find((v) => v.address === (vault || vaults?.[0]?.address));
  const owned = useReadContract({ address: npm, abi: NPM_ABI, functionName: 'balanceOf', args: [address!], query: { enabled: !!npm && !!address, refetchInterval: 5000 } });
  const firstId = useReadContract({ address: npm, abi: NPM_ABI, functionName: 'tokenOfOwnerByIndex', args: [address!, 0n], query: { enabled: !!npm && !!address && (owned.data as bigint | undefined ?? 0n) > 0n } });
  const id = tokenId ? BigInt(tokenId) : (firstId.data as bigint | undefined);
  const pos = useReadContract({ address: npm, abi: NPM_ABI, functionName: 'positions', args: [id ?? 0n], query: { enabled: !!npm && id !== undefined } });
  const r = pos.data as any;
  const spot = target?.spotTick ?? 0;
  const ethUsd = target ? ethUsdFromTick(d, spot) : 3000;
  let posValue = 0n;
  let inRange = false;
  if (r && target) {
    const [a0, a1] = amountsForLiquidity(target.sqrtPriceX96, getSqrtPriceAtTick(Number(r[5])), getSqrtPriceAtTick(Number(r[6])), BigInt(r[7]));
    posValue = value(a0 + BigInt(r[10]), a1 + BigInt(r[11]), target.sqrtPriceX96);
    inRange = spot >= Number(r[5]) && spot < Number(r[6]);
  }

  const createDemoPosition = async () => {
    if (!npm || !target) return;
    await run('Create v3 pool', { address: npm, abi: NPM_ABI, functionName: 'createAndInitializePoolIfNecessary', args: [d.token0, d.token1, 500, target.sqrtPriceX96] });
    const c = alignTick(spot, 10);
    const [a0, a1] = d.wethIsToken0 ? [parseUnits('2', 18), parseUnits('6000', 6)] : [parseUnits('6000', 6), parseUnits('2', 18)];
    for (const [t, amt] of [[p.t0, a0], [p.t1, a1]] as const) await run(`Approve ${t.symbol}`, { address: t.address, abi: erc20Abi, functionName: 'approve', args: [npm, amt] });
    await run('Mint v3 position', {
      address: npm,
      abi: NPM_ABI,
      functionName: 'mint',
      args: [{ token0: d.token0, token1: d.token1, fee: 500, tickLower: c - 1200, tickUpper: c + 400, amount0Desired: a0, amount1Desired: a1, amount0Min: 0n, amount1Min: 0n, recipient: address!, deadline: BigInt(Math.floor(Date.now() / 1000) + 3600) }],
    });
  };

  const migrate = async () => {
    if (!npm || id === undefined || !target) return;
    await run('Approve position NFT', { address: npm, abi: NPM_ABI, functionName: 'approve', args: [d.migrationRouter!, id] });
    await run('Migrate into vault', { address: d.migrationRouter!, abi: MigrationRouterAbi, functionName: 'migrateV3', args: [npm, id, target.address, 0n, BigInt(Math.floor(Date.now() / 1000) + 3600)] });
  };

  return (
    <>
      {!npm && <p className="warnbox">No {label} position manager in this deployment.</p>}
      <div className="grid g2" style={{ marginTop: 16 }}>
        <div className="card">
          <h2>1 · Your position</h2>
          <div className="field">
            <label>{label} position id</label>
            <input placeholder={id !== undefined ? String(id) : 'token id'} value={tokenId} onChange={(e) => setTokenId(e.target.value)} />
            <span className="hint">You own {owned.data !== undefined ? String(owned.data) : '—'} v3 positions. Staked Aerodrome positions: withdraw from the gauge first (pays out AERO).</span>
          </div>
          {r ? (
            <div className="kv" style={{ marginTop: 12 }}>
              <div className="k">Range</div><div className="v">[{Number(r[5])}, {Number(r[6])}]</div>
              <div className="k">Status</div><div className="v">{inRange ? <span className="badge ok">in range</span> : <span className="badge bad">out of range — earning nothing</span>}</div>
              <div className="k">Value now</div><div className="v">{usd(d, posValue, ethUsd)}</div>
              <div className="k">Uncollected fees</div><div className="v">{fmt(BigInt(r[10]), p.t0.decimals)} {p.t0.symbol} + {fmt(BigInt(r[11]), p.t1.decimals)} {p.t1.symbol}</div>
            </div>
          ) : (
            <div className="muted" style={{ marginTop: 12 }}>No position selected.</div>
          )}
          {d.chainId === 31337 && npm === d.v3PositionManager && (
            <button className="btn" style={{ marginTop: 12 }} disabled={!address || busy} onClick={createDemoPosition}>Create a demo v3 position (local)</button>
          )}
        </div>
        <div className="card">
          <h2>2 · Target vault</h2>
          <select value={vault} onChange={(e) => setVault(e.target.value)}>
            {vaults?.map((v) => <option key={v.address} value={v.address}>{v.name}</option>)}
          </select>
          {target && (
            <div className="kv" style={{ marginTop: 12 }}>
              <div className="k">Passport</div><div className="v"><TierBadge tier={target.tier} /></div>
              <div className="k">Alpha since inception</div><div className="v">{bps(target.alphaBps.inception)} (E {alpha(target.alphaIndex)})</div>
              <div className="k">Rebalances</div><div className="v">{target.rebalanceCount}</div>
              <div className="k">Fee</div><div className="v">{target.mandate.performanceFeeBps / 100}% of alpha only</div>
            </div>
          )}
          <button className="btn primary" style={{ marginTop: 16 }} disabled={!address || id === undefined || !r || busy} onClick={migrate}>Migrate in one transaction</button>
        </div>
      </div>
    </>
  );
}
