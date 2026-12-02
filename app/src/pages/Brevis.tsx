import { useState } from 'react';
import { useAccount } from 'wagmi';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { useDeployment, useHealth, usePassport, useVaults } from '../lib/hooks';
import { api } from '../lib/api';
import { ago, short } from '../lib/format';
import { Stat, TierBadge, useToast, errorText } from '../components/ui';

const bpsTxt = (x: any) => `${(Number(x) / 100).toFixed(2)}%`;

/**
 * Release 4 Brevis apps: import a proven track record from another passport deployment, and publish a private ZK
 * backtest (the strategy stays hidden behind a commitment; only its mandate compliance and results are public).
 */
export function TrackRecord() {
  const d = useDeployment();
  const { address } = useAccount();
  const toast = useToast();
  const qc = useQueryClient();
  const { data: pp } = usePassport(address);
  const { data: vaults } = useVaults();
  const { data: records } = useQuery({ queryKey: ['brevis'], queryFn: () => api<any>('/brevis/records'), refetchInterval: 6000 });
  const [busy, setBusy] = useState(false);
  const [last, setLast] = useState<any>(null);
  const [bt, setBt] = useState({ 'k-ticks': 600, 't-ticks': 300, salt: Math.floor(Math.random() * 1e9), 'min-ticks': 50, 'max-ticks': 2000, 'max-rebalances': 16 });
  const { data: health } = useHealth();
  const local = !!health?.demo; // the Brevis bridge runs with the demo services (local chain or testnet)
  const call = async (path: string, body: any, label: string) => {
    setBusy(true);
    try {
      const r = await api(path, { method: 'POST', body: JSON.stringify(body) });
      setLast(r);
      toast(`${label}: constraints satisfied${r.tx ? ', callback delivered' : ''}`);
      qc.invalidateQueries();
    } catch (e) {
      toast(`${label} failed: ${errorText(e)}`, true);
    } finally {
      setBusy(false);
    }
  };
  const v0 = vaults?.[0];
  return (
    <div className="grid g2">
      <div className="grid" style={{ alignContent: 'start' }}>
        <div className="card">
          <div className="spread"><h2>Import a proven track record</h2>{pp && <TierBadge tier={pp.tier} />}</div>
          <p className="muted" style={{ marginTop: 0 }}>
            A Brevis circuit proves your consecutive <code>EpochAttested</code> history on another passport deployment (alpha index, drawdown,
            TVL); TrackRecordImporter credits it to your passport (capped at 90 imported epochs).
            {local && d.legacyPassport && <> Here the source is a second passport deployment ({short(d.legacyPassport)}) standing in for another chain.</>}
          </p>
          {pp && (
            <div className="grid g3" style={{ marginBottom: 10 }}>
              <Stat k="Epochs" v={String(pp.passport?.epochs ?? 0)} />
              <Stat k="Imported" v={String(pp.importedEpochs ?? 0)} />
              <Stat k="Avg alpha" v={pp.avgAlphaBps !== undefined ? bpsTxt(pp.avgAlphaBps) : '—'} />
            </div>
          )}
          <button className="btn primary" disabled={!address || busy || !local} onClick={() => call('/dev/brevis/import', { curator: address }, 'Import')}>
            Prove &amp; import my history
          </button>
          {!local && <p className="note">On Base, run the circuit (circuits/trackrecord) through Brevis' gateway; BrevisRequest delivers the verified output.</p>}
        </div>
        <div className="card">
          <h2>Private ZK backtest</h2>
          <p className="muted" style={{ marginTop: 0 }}>
            Replays a range strategy over the pool’s proven swap history against HODL (fee capture included). Width and trigger stay private
            (keccak commitment); the circuit proves they sit inside the mandate bounds.
          </p>
          <div className="grid g3">
            {(Object.keys(bt) as (keyof typeof bt)[]).map((k) => (
              <div key={k}>
                <label className="muted" style={{ fontSize: 12 }}>{k}{['k-ticks', 't-ticks', 'salt'].includes(k) ? ' (private)' : ''}</label>
                <input type="number" value={bt[k]} onChange={(e) => setBt({ ...bt, [k]: Number(e.target.value) })} />
              </div>
            ))}
          </div>
          <div className="row" style={{ marginTop: 8 }}>
            <button className="btn" disabled={busy || !local} onClick={() => call('/dev/brevis/backtest', { ...bt, dryRun: true }, 'Backtest (dry run)')}>Run &amp; check constraints</button>
            <button className="btn primary" disabled={busy || !local} onClick={() => call('/dev/brevis/backtest', bt, 'Backtest')}>Prove &amp; publish</button>
          </div>
          {v0 && <p className="muted" style={{ fontSize: 12 }}>Mandate bounds default to a typical ETH/USDC mandate; use your vault’s ({v0.name}).</p>}
        </div>
        {last && (
          <div className="card">
            <h3>Last result</h3>
            <pre className="mono" style={{ fontSize: 11, whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}>{JSON.stringify(last.summary ?? last, null, 2)}</pre>
            {last.tx && <p className="muted mono">tx {last.tx}</p>}
          </div>
        )}
      </div>
      <div className="grid" style={{ alignContent: 'start' }}>
        <div className="card">
          <h2>Imported records</h2>
          {(records?.imports ?? []).map((e: any) => (
            <div key={e.id} className="check">
              <span className="dot ok" />
              <span className="mono">{short(e.args.curator)}</span>
              <span className="muted">{e.args.epochs} epochs · avg {bpsTxt(e.args.avgAlphaBps)}/epoch · blocks {e.args.fromBlock}–{e.args.toBlock}</span>
              <span className="muted" style={{ marginLeft: 'auto' }}>{ago(e.ts)}</span>
            </div>
          ))}
          {!records?.imports?.length && <div className="muted">None yet.</div>}
        </div>
        <div className="card">
          <h2>Verified backtests</h2>
          {(records?.backtests ?? []).map((e: any) => (
            <div key={e.id} className="check">
              <span className="dot ok" />
              <span className="mono">{String(e.args.strategyCommitment ?? e.args.commitment).slice(0, 12)}…</span>
              <span className="muted">alpha vs HODL {bpsTxt(e.args.alphaBps)} · {e.args.rebalances} rebalances · mandate {String(e.args.mandateHash).slice(0, 10)}…</span>
              <span className="muted" style={{ marginLeft: 'auto' }}>{ago(e.ts)}</span>
            </div>
          ))}
          {!records?.backtests?.length && <div className="muted">None yet.</div>}
        </div>
      </div>
    </div>
  );
}

export function BrevisPage() {
  return (
    <>
      <h1>Track records &amp; ZK backtests</h1>
      <p className="sub">Brevis coprocessor apps: portable, proven curator history.</p>
      <div style={{ marginTop: 16 }}><TrackRecord /></div>
    </>
  );
}
