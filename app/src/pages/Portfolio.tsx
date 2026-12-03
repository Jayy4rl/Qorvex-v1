import { Link } from 'react-router-dom';
import { useAccount } from 'wagmi';
import { useQuery } from '@tanstack/react-query';
import { api } from '../lib/api';
import { useDeployment, useVaults } from '../lib/hooks';
import { ago, bps, ethUsdFromTick, fmt, pair, usd } from '../lib/format';
import { Stat } from '../components/ui';

export function Portfolio() {
  const d = useDeployment();
  const p = pair(d);
  const { address } = useAccount();
  const { data } = useQuery({ queryKey: ['portfolio', address], queryFn: () => api<any>(`/portfolio/${address}`), enabled: !!address, refetchInterval: 5000 });
  if (!address) return <p className="note">Connect a wallet to see your positions.</p>;
  const positions = data?.positions ?? [];
  const { data: vaults } = useVaults();
  const ethUsd = vaults?.[0] ? ethUsdFromTick(d, vaults[0].spotTick) : 3000;
  const total: bigint = positions.reduce((a: bigint, x: any) => a + (x.positionValue as bigint), 0n);
  const hodl: bigint = positions.reduce((a: bigint, x: any) => a + (x.hodlValue as bigint), 0n);
  const alphaBps = hodl > 0n ? Number(((total - hodl) * 10_000n) / (hodl as bigint)) : 0;
  return (
    <>
      <h1>Portfolio</h1>
      <p className="sub">Your position next to what you would hold had you never deposited. Curators are paid only on the difference.</p>
      <div className="grid g3" style={{ margin: '18px 0' }}>
        <Stat k="Position value" v={usd(d, total, ethUsd)} />
        <Stat k="Value had you held" v={usd(d, hodl, ethUsd)} s="your deposited tokens at today's reference price" />
        <Stat k="Alpha earned" v={bps(alphaBps)} tone={alphaBps >= 0 ? 'pos' : 'neg'} s="net of curator and protocol fees" />
      </div>
      <div className="card" style={{ padding: 0, overflowX: 'auto' }}>
        <table>
          <thead>
            <tr>
              <th>Vault</th>
              <th>Shares</th>
              <th>Value</th>
              <th>Had you held</th>
              <th>Alpha</th>
              <th>Deposited</th>
              <th>Queued exits</th>
            </tr>
          </thead>
          <tbody>
            {positions.map((x: any) => (
              <tr key={x.vault}>
                <td>
                  <Link to={`/vault/${x.vault}`}>{x.name}</Link>
                </td>
                <td>{fmt(x.shares, 18)}</td>
                <td>{usd(d, x.positionValue, ethUsd)}</td>
                <td>{usd(d, x.hodlValue, ethUsd)}</td>
                <td className={x.alphaBps >= 0 ? 'pos' : 'neg'}>{bps(x.alphaBps)}</td>
                <td>
                  {fmt(x.deposited0, p.t0.decimals)} {p.t0.symbol} + {fmt(x.deposited1, p.t1.decimals)} {p.t1.symbol}
                </td>
                <td>{x.queued.length ? x.queued.map((q: any) => `#${q.requestId}`).join(', ') : '—'}</td>
              </tr>
            ))}
            {!positions.length && (
              <tr>
                <td colSpan={7} className="empty">
                  No positions yet. <Link to="/explore">Explore vaults</Link>.
                </td>
              </tr>
            )}
          </tbody>
        </table>
      </div>
      <h2 style={{ marginTop: 24 }}>Alerts</h2>
      <div className="card">
        {(data?.alerts ?? []).slice(0, 12).map((a: any) => (
          <div key={a.id} className="check">
            <span className={`dot ${a.severity === 'critical' ? 'bad' : a.severity === 'warning' ? 'warn' : 'ok'}`} />
            <span style={{ fontWeight: 600 }}>{a.kind}</span>
            <span className="muted">{a.message}</span>
            <span className="muted" style={{ marginLeft: 'auto' }}>{ago(a.ts)}</span>
          </div>
        ))}
        {!data?.alerts?.length && <div className="muted">No alerts: mandate changes, curator freezes and tier changes show up here.</div>}
      </div>
    </>
  );
}
