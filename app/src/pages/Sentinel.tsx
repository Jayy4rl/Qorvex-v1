import { useState } from 'react';
import { useAccount, useReadContract, useBlock } from 'wagmi';
import { SentinelModuleAbi } from '@qorvex/sdk';
import { useAlerts, useDeployment, useVault, useVaults } from '../lib/hooks';
import { ago, dateTime, ethUsdFromTick, fmt, pctOf, short, usd } from '../lib/format';
import { Check, RangeBar, Stat, useTx } from '../components/ui';

function VaultMonitor({ addr }: { addr: string }) {
  const d = useDeployment();
  const { address } = useAccount();
  const { data: v } = useVault(addr);
  const { data: alerts } = useAlerts(addr);
  const { run, busy } = useTx();
  const { data: block } = useBlock({ watch: true });
  const [hours, setHours] = useState(24);
  const owner = useReadContract({ address: d.sentinelModule, abi: SentinelModuleAbi, functionName: 'owner' });
  const deviation = useReadContract({ address: d.sentinelModule, abi: SentinelModuleAbi, functionName: 'currentDeviation', args: [addr as `0x${string}`], query: { refetchInterval: 4000 } });
  if (!v) return <div className="muted">Loading…</div>;
  const now = Number(block?.timestamp ?? 0n);
  const isModule = v.sentinel.toLowerCase() === d.sentinelModule.toLowerCase();
  const canAct = isModule && address?.toLowerCase() === (owner.data as string | undefined)?.toLowerCase();
  const ethUsd = ethUsdFromTick(d, v.spotTick);
  const queued = (v.pendingSeniorShares as bigint) + (v.pendingJuniorShares as bigint);
  const call = (label: string, functionName: string, args: unknown[]) => run(label, { address: d.sentinelModule, abi: SentinelModuleAbi, functionName, args });
  return (
    <div className="grid">
      <div className="grid g4">
        <Stat k="Price guard" v={v.consensus.ok ? 'agree' : 'FAILING'} tone={v.consensus.ok ? 'pos' : 'neg'} s={v.consensusReason} />
        <Stat k="Spot vs TWAP" v={`${deviation.data !== undefined ? String(deviation.data) : '—'} ticks`} s="auto-derisk re-check threshold 150" />
        <Stat k="Rejected intents (epoch)" v={String(v.rejectionsThisEpoch)} tone={v.rejectionsThisEpoch > 0 ? 'neg' : undefined} />
        <Stat k="Exit queue" v={`${pctOf(queued, v.totalSupply).toFixed(2)}%`} s={`${fmt(queued, 18)} shares pending`} />
      </div>
      <div className="grid g5">
        <div className="grid" style={{ alignContent: 'start' }}>
          <div className="card">
            <h2>Position &amp; prices</h2>
            <RangeBar lower={v.tickLower} upper={v.tickUpper} spot={v.spotTick} refTick={v.consensus.twapTick} oracle={v.consensus.oracleTick} liquidity={v.liquidity} />
            <div className="kv" style={{ marginTop: 12 }}>
              <div className="k">TVL</div><div className="v">{usd(d, v.tvl, ethUsd)}</div>
              <div className="k">Curator</div><div className="v mono">{short(v.curator)} · key {short(v.curatorKey)}</div>
              <div className="k">Frozen</div><div className="v">{Number(v.frozenUntil) > now ? `until ${dateTime(v.frozenUntil)}` : 'no'}</div>
              <div className="k">Headroom</div><div className="v">{v.mandate.maxRebalancesPerEpoch - v.rebalancesThisEpoch} rebalances · {((v.mandate.maxMovePerEpochBps - v.movedBpsThisEpoch) / 100).toFixed(0)}% move budget</div>
              <div className="k">Curator last active</div><div className="v">epoch {String(v.lastCuratorEpoch)} (now {String(v.epoch)})</div>
            </div>
          </div>
          <div className="card">
            <h2>Queued mandate changes</h2>
            {v.changes.filter((c: any) => c.status === 'queued').map((c: any) => (
              <div key={c.id} className="check">
                <span className="dot warn" />
                <span>#{c.id} {['mandate', 'curator key', 'curator replacement'][Number(c.kind)]}</span>
                <span className="muted">executes {dateTime(c.eta)}</span>
                <button className="btn sm danger" style={{ marginLeft: 'auto' }} disabled={!canAct || busy} onClick={() => call(`Veto #${c.id}`, 'vetoMandate', [BigInt(c.id)])}>Veto</button>
              </div>
            ))}
            {!v.changes.some((c: any) => c.status === 'queued') && <div className="muted">Nothing queued.</div>}
          </div>
          <div className="card">
            <h2>Alerts</h2>
            {(alerts ?? []).slice(0, 12).map((a: any) => (
              <div key={a.id} className="check">
                <span className={`dot ${a.severity === 'critical' ? 'bad' : a.severity === 'warning' ? 'warn' : 'ok'}`} />
                <span style={{ fontWeight: 600 }}>{a.kind}</span>
                <span className="muted">{a.message}</span>
                <span className="muted" style={{ marginLeft: 'auto' }}>{ago(a.ts)}</span>
              </div>
            ))}
            {!alerts?.length && <div className="muted">No alerts for this vault.</div>}
          </div>
        </div>
        <div className="grid" style={{ alignContent: 'start' }}>
          <div className="card">
            <h2>Actions</h2>
            {!isModule && <p className="warnbox">This vault’s sentinel is {short(v.sentinel)}, not the protocol SentinelModule.</p>}
            {isModule && !canAct && <p className="note">Connect the sentinel owner ({short(owner.data as string)}) to act. Every action is one transaction and only moves funds to idle or to the safe range.</p>}
            <div className="grid">
              <button className="btn danger" disabled={!canAct || busy} onClick={() => call('Derisk', 'derisk', [addr])}>Derisk: pull liquidity to idle</button>
              <div className="row">
                <input type="number" value={hours} style={{ maxWidth: 100 }} onChange={(e) => setHours(Number(e.target.value))} />
                <span className="muted">hours (max {7 * 24})</span>
                <button className="btn" disabled={!canAct || busy} onClick={() => call('Freeze curator', 'freezeCurator', [addr, BigInt(hours * 3600)])}>Freeze curator</button>
              </div>
              <button className="btn" disabled={!canAct || busy} onClick={() => call('Widen to safe range', 'widenToSafeRange', [addr])}>Widen to safe range (±{((1.0001 ** (v.mandate.safeWidthTicks / 2) - 1) * 100).toFixed(1)}%)</button>
              <button className="btn danger" disabled={!canAct || busy} onClick={() => call('Slash for drawdown breach', 'slashBond', [addr, 2500, false])}>Slash 25% of bond (drawdown breach only)</button>
            </div>
          </div>
          <div className="card">
            <h3>What the sentinel can never do</h3>
            <Check pass rule="Move funds out of the vault" detail="impossible" />
            <Check pass rule="Change fees" detail="impossible" />
            <Check pass rule="Unfreeze early" detail="freezes only extend" />
          </div>
        </div>
      </div>
    </div>
  );
}

export function Sentinel() {
  const { data: vaults } = useVaults();
  const [sel, setSel] = useState('');
  const addr = sel || vaults?.[0]?.address;
  return (
    <>
      <div className="spread">
        <div>
          <h1>Sentinel</h1>
          <p className="sub">Monitoring and bounded emergency actions. Reactive Network triggers a derisk on large price moves; the module re-checks on-chain before acting.</p>
        </div>
        <select style={{ maxWidth: 320 }} value={addr ?? ''} onChange={(e) => setSel(e.target.value)}>
          {vaults?.map((v) => <option key={v.address} value={v.address}>{v.name} · {short(v.address)}</option>)}
        </select>
      </div>
      <div style={{ marginTop: 16 }}>{addr ? <VaultMonitor addr={addr} /> : <div className="empty">No vaults.</div>}</div>
    </>
  );
}
