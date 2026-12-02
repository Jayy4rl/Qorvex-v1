import { useState } from 'react';
import { useReadContract } from 'wagmi';
import type { Address } from 'viem';
import { SentinelModuleAbi } from '@qorvex/sdk';
import { useDeployment } from '../lib/hooks';
import { useTx } from './ui';

/** Fields a sentinel may tighten (the registry applies risk-reducing changes immediately). */
const TIGHTEN: { key: string; label: string; dir: 'down' | 'up' }[] = [
  { key: 'maxWidthTicks', label: 'Max range width (ticks)', dir: 'down' },
  { key: 'maxMoveBps', label: 'Max move per rebalance (bps)', dir: 'down' },
  { key: 'maxRebalancesPerEpoch', label: 'Max rebalances / epoch', dir: 'down' },
  { key: 'maxSwapBpsOfDepth', label: 'Max swap (bps of depth)', dir: 'down' },
  { key: 'priceToleranceBps', label: 'Price tolerance (bps)', dir: 'down' },
  { key: 'minRebalanceInterval', label: 'Min rebalance interval (s)', dir: 'up' },
];

export function mandateArg(m: any) {
  return {
    ...Object.fromEntries(Object.entries(m).map(([k, x]) => [k, typeof x === 'string' && /^\d+$/.test(x) ? Number(x) : x])),
    maxTvl: BigInt(m.maxTvl),
  };
}

export function SentinelPowers({ v, canAct }: { v: any; canAct: boolean }) {
  const d = useDeployment();
  const { run, busy } = useTx();
  const [bps, setBps] = useState(2500);
  const [basis, setBasis] = useState<'drawdown' | 'violation'>('drawdown');
  const [newCurator, setNewCurator] = useState('');
  const [newKey, setNewKey] = useState('');
  const [edits, setEdits] = useState<Record<string, string>>({});
  const [trigger, setTrigger] = useState('');
  const [minDev, setMinDev] = useState('150');
  const [win, setWin] = useState('600');
  const curDev = useReadContract({ address: d.sentinelModule, abi: SentinelModuleAbi, functionName: 'minDeviationTicks' });
  const curWin = useReadContract({ address: d.sentinelModule, abi: SentinelModuleAbi, functionName: 'deviationWindow' });
  const call = (label: string, functionName: string, args: unknown[]) => run(label, { address: d.sentinelModule, abi: SentinelModuleAbi, functionName, args });
  const tightened = () => {
    const m = mandateArg(v.mandate);
    for (const [k, x] of Object.entries(edits)) if (x !== '') (m as any)[k] = Number(x);
    return m;
  };
  return (
    <>
      <div className="card">
        <h2>Slash the curator bond</h2>
        <p className="muted" style={{ marginTop: 0 }}>Slashed bond shares are burned to depositors. Drawdown slashing requires the alpha index to breach the mandate’s declared max drawdown (checked on-chain); violation slashing requires a confirmed rejected-intent violation this epoch.</p>
        <div className="row">
          <select value={basis} onChange={(e) => setBasis(e.target.value as any)} style={{ maxWidth: 220 }}>
            <option value="drawdown">Drawdown breach</option>
            <option value="violation">Confirmed mandate violation</option>
          </select>
          <input type="number" value={bps} min={1} max={10000} style={{ maxWidth: 100 }} onChange={(e) => setBps(Number(e.target.value))} />
          <span className="muted">bps of bond</span>
          <button className="btn danger" disabled={!canAct || busy} onClick={() => call(`Slash ${bps / 100}%`, 'slashBond', [v.address, bps, basis === 'violation'])}>Slash</button>
        </div>
      </div>
      <div className="card">
        <h2>Replace the curator</h2>
        <p className="muted" style={{ marginTop: 0 }}>Queued behind the vault timelock; depositors may exit or object meanwhile.</p>
        <input placeholder="new curator address" value={newCurator} onChange={(e) => setNewCurator(e.target.value)} />
        <input placeholder="new signing key address" value={newKey} style={{ marginTop: 6 }} onChange={(e) => setNewKey(e.target.value)} />
        <button className="btn" style={{ marginTop: 8 }} disabled={!canAct || busy || !newCurator || !newKey} onClick={() => call('Propose curator replacement', 'proposeCuratorReplacement', [v.address, newCurator as Address, newKey as Address])}>
          Propose replacement
        </button>
      </div>
      <div className="card">
        <h2>Tighten the mandate</h2>
        <p className="muted" style={{ marginTop: 0 }}>Risk-reducing edits apply immediately; anything else would be queued like a curator change.</p>
        <div className="grid g2">
          {TIGHTEN.map((f) => (
            <div key={f.key}>
              <label className="muted" style={{ fontSize: 12 }}>{f.label} ({f.dir === 'down' ? 'lower' : 'higher'} is tighter)</label>
              <input placeholder={String(v.mandate[f.key])} value={edits[f.key] ?? ''} onChange={(e) => setEdits({ ...edits, [f.key]: e.target.value })} />
            </div>
          ))}
        </div>
        <button className="btn" style={{ marginTop: 8 }} disabled={!canAct || busy || !Object.values(edits).some(Boolean)} onClick={() => call('Tighten mandate', 'tightenMandate', [v.address, tightened()])}>
          Apply tightened mandate
        </button>
      </div>
      <div className="card">
        <h2>Automated trigger</h2>
        <p className="muted" style={{ marginTop: 0 }}>Reactive Network’s callback (or another authorised trigger) may request a derisk; the module re-checks spot vs TWAP on-chain. Current threshold {String(curDev.data ?? '…')} ticks over {String(curWin.data ?? '…')}s.</p>
        <div className="row">
          <input placeholder="trigger address" value={trigger} onChange={(e) => setTrigger(e.target.value)} />
          <button className="btn sm" disabled={!canAct || busy || !trigger} onClick={() => call('Allow trigger', 'setTrigger', [trigger as Address, true])}>Allow</button>
          <button className="btn sm" disabled={!canAct || busy || !trigger} onClick={() => call('Revoke trigger', 'setTrigger', [trigger as Address, false])}>Revoke</button>
        </div>
        <div className="row" style={{ marginTop: 6 }}>
          <input type="number" value={minDev} style={{ maxWidth: 100 }} onChange={(e) => setMinDev(e.target.value)} />
          <span className="muted">ticks</span>
          <input type="number" value={win} style={{ maxWidth: 100 }} onChange={(e) => setWin(e.target.value)} />
          <span className="muted">s window</span>
          <button className="btn sm" disabled={!canAct || busy} onClick={() => call('Set trigger params', 'setTriggerParams', [Number(minDev), Number(win)])}>Save</button>
        </div>
      </div>
    </>
  );
}
