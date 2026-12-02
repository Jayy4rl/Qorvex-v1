import { useState } from 'react';
import { useAccount, useReadContracts } from 'wagmi';
import { useQuery } from '@tanstack/react-query';
import type { Address } from 'viem';
import { MorphoAdapterAbi, parseUnits } from '@qorvex/sdk';
import { api, API_URL } from '../lib/api';
import { useDeployment, useVaults } from '../lib/hooks';
import { bps, fmt, short } from '../lib/format';
import { TierBadge, useTx } from '../components/ui';

const MORPHO_ABI = [
  { type: 'function', name: 'allocate', stateMutability: 'nonpayable', inputs: [{ name: 'adapter', type: 'address' }, { name: 'data', type: 'bytes' }, { name: 'assets', type: 'uint256' }], outputs: [] },
  { type: 'function', name: 'deallocate', stateMutability: 'nonpayable', inputs: [{ name: 'adapter', type: 'address' }, { name: 'data', type: 'bytes' }, { name: 'assets', type: 'uint256' }], outputs: [] },
  { type: 'function', name: 'deposit', stateMutability: 'nonpayable', inputs: [{ name: 'assets', type: 'uint256' }, { name: 'onBehalf', type: 'address' }], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'totalAssets', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'allocation', stateMutability: 'view', inputs: [{ name: 'id', type: 'bytes32' }], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'absoluteCap', stateMutability: 'view', inputs: [{ name: 'id', type: 'bytes32' }], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'isAllocator', stateMutability: 'view', inputs: [{ name: 'a', type: 'address' }], outputs: [{ type: 'bool' }] },
] as const;
const ERC20 = [
  { type: 'function', name: 'approve', stateMutability: 'nonpayable', inputs: [{ name: 's', type: 'address' }, { name: 'a', type: 'uint256' }], outputs: [{ type: 'bool' }] },
  { type: 'function', name: 'balanceOf', stateMutability: 'view', inputs: [{ name: 'a', type: 'address' }], outputs: [{ type: 'uint256' }] },
] as const;

function MorphoPanel() {
  const d = useDeployment();
  const { address } = useAccount();
  const { run, busy } = useTx();
  const [amt, setAmt] = useState('20000');
  const [dep, setDep] = useState('50000');
  const [gate, setGate] = useState({ minTier: '', haircut: '', buffer: '' });
  const mv = d.morphoVault as Address | undefined;
  const ad = d.morphoAdapter as Address | undefined;
  const reads = useReadContracts({
    contracts: mv && ad
      ? [
          { address: ad, abi: MorphoAdapterAbi, functionName: 'realAssets' },
          { address: ad, abi: MorphoAdapterAbi, functionName: 'adapterId' },
          { address: ad, abi: MorphoAdapterAbi, functionName: 'minTier' },
          { address: ad, abi: MorphoAdapterAbi, functionName: 'haircutBps' },
          { address: mv, abi: MORPHO_ABI, functionName: 'totalAssets' },
          { address: d.usdc, abi: ERC20, functionName: 'balanceOf', args: [mv] },
          { address: mv, abi: MORPHO_ABI, functionName: 'isAllocator', args: [address ?? '0x0000000000000000000000000000000000000000'] },
          { address: ad, abi: MorphoAdapterAbi, functionName: 'qorvexVault' },
        ]
      : [],
    query: { refetchInterval: 5000 },
  });
  if (!mv || !ad) return <p className="note">No Morpho Vault V2 in this deployment. On Base, a Morpho curator enables the MorphoAdapter through Morpho’s own timelocked curator flow.</p>;
  const r = reads.data?.map((x) => x.result) ?? [];
  const isAlloc = r[6] === true;
  return (
    <div className="card">
      <h2>Morpho Vault V2 → Qorvex (MorphoAdapter)</h2>
      <div className="kv">
        <div className="k">Morpho vault</div><div className="v mono">{short(mv)}</div>
        <div className="k">Adapter → Qorvex vault</div><div className="v mono">{short(ad)} → {short(r[7] as string)}</div>
        <div className="k">Morpho total assets</div><div className="v">{r[4] !== undefined ? fmt(r[4] as bigint, 6, 2) : '—'} USDC</div>
        <div className="k">Idle in Morpho vault</div><div className="v">{r[5] !== undefined ? fmt(r[5] as bigint, 6, 2) : '—'} USDC</div>
        <div className="k">Adapter realAssets()</div><div className="v">{r[0] !== undefined ? fmt(r[0] as bigint, 6, 2) : '—'} USDC</div>
        <div className="k">Valuation</div><div className="v">reference price − {Number(r[3] ?? 0) / 100}% haircut</div>
        <div className="k">Passport gate</div><div className="v">tier ≥ {String(r[2] ?? 0)}</div>
      </div>
      {!isAlloc && <p className="note" style={{ marginTop: 12 }}>Connect the Morpho allocator (local dev account “Allocator”) to allocate.</p>}
      <div className="grid g2" style={{ marginTop: 12 }}>
        <div className="field">
          <label>Deposit USDC into the Morpho vault</label>
          <div className="row" style={{ flexWrap: 'nowrap' }}>
            <input value={dep} onChange={(e) => setDep(e.target.value)} />
            <button
              className="btn"
              disabled={!address || busy}
              onClick={async () => {
                await run('Approve USDC', { address: d.usdc, abi: ERC20, functionName: 'approve', args: [mv, parseUnits(dep, 6)] });
                await run('Deposit into Morpho', { address: mv, abi: MORPHO_ABI, functionName: 'deposit', args: [parseUnits(dep, 6), address!] });
              }}
            >
              Deposit
            </button>
          </div>
        </div>
        <div className="field">
          <label>Allocate / deallocate (USDC)</label>
          <div className="row" style={{ flexWrap: 'nowrap' }}>
            <input value={amt} onChange={(e) => setAmt(e.target.value)} />
            <button className="btn primary" disabled={!isAlloc || busy} onClick={() => run('Allocate', { address: mv, abi: MORPHO_ABI, functionName: 'allocate', args: [ad, '0x', parseUnits(amt, 6)] })}>Allocate</button>
            <button className="btn" disabled={!isAlloc || busy} onClick={() => run('Deallocate', { address: mv, abi: MORPHO_ABI, functionName: 'deallocate', args: [ad, '0x', parseUnits(amt, 6)] })}>Deallocate</button>
          </div>
        </div>
      </div>
      <div className="field" style={{ marginTop: 12 }}>
        <label>Adapter risk parameters (Morpho vault owner)</label>
        <div className="row" style={{ flexWrap: 'nowrap' }}>
          <input placeholder={`min tier (${String(r[2] ?? 0)})`} value={gate.minTier} onChange={(e) => setGate({ ...gate, minTier: e.target.value })} />
          <input placeholder={`haircut bps (${String(r[3] ?? 0)}, ≤2000)`} value={gate.haircut} onChange={(e) => setGate({ ...gate, haircut: e.target.value })} />
          <input placeholder="dealloc buffer bps (≤1000)" value={gate.buffer} onChange={(e) => setGate({ ...gate, buffer: e.target.value })} />
          <button
            className="btn"
            disabled={!address || busy || !gate.minTier || !gate.haircut || !gate.buffer}
            onClick={() => run('Set adapter params', { address: ad, abi: MorphoAdapterAbi, functionName: 'setParams', args: [Number(gate.minTier), Number(gate.haircut), Number(gate.buffer)] })}
          >
            Save
          </button>
        </div>
      </div>
      <p className="muted" style={{ fontSize: 12 }}>Allocation swaps part of the single asset into the pair inside one PoolManager unlock and deposits; deallocation redeems and zaps back. The Qorvex vault’s exit parity applies to the adapter like any depositor.</p>
    </div>
  );
}

export function Allocator() {
  const { data: passports } = useQuery({ queryKey: ['passports'], queryFn: () => api<any[]>('/passports'), refetchInterval: 8000 });
  const { data: vaults } = useVaults();
  return (
    <>
      <h1>Allocators</h1>
      <p className="sub">Machine-readable curator passports (API + EAS) and the Morpho Vault V2 adapter for routing capital under your own caps and timelocks.</p>
      <div className="grid" style={{ marginTop: 16 }}>
        <div className="card" style={{ overflowX: 'auto' }}>
          <div className="spread">
            <h2>Curator passports</h2>
            <a className="mono" href={`${API_URL}/passports`} target="_blank" rel="noreferrer">GET /passports</a>
          </div>
          <table>
            <thead><tr><th>Curator</th><th>Tier</th><th>Attested epochs</th><th>Avg epoch alpha</th><th>Current drawdown</th><th>Worst drawdown</th><th>Vaults</th><th>Latest EAS UID</th></tr></thead>
            <tbody>
              {(passports ?? []).map((p) => (
                <tr key={p.curator}>
                  <td className="mono">{short(p.curator)}</td>
                  <td><TierBadge tier={p.tier} /></td>
                  <td>{p.epochs}</td>
                  <td>{bps(Number(p.avgAlphaBps))}</td>
                  <td>{bps(-p.currentDrawdownBps)}</td>
                  <td>{bps(-p.worstDrawdownBps)}</td>
                  <td>{(vaults ?? []).filter((v) => v.curator.toLowerCase() === p.curator.toLowerCase()).length}</td>
                  <td className="mono">{p.lastAttestation && !/^0x0+$/.test(p.lastAttestation) ? short(p.lastAttestation) : '—'}</td>
                </tr>
              ))}
              {!passports?.length && <tr><td colSpan={8} className="empty">No curators yet.</td></tr>}
            </tbody>
          </table>
        </div>
        <MorphoPanel />
      </div>
    </>
  );
}
