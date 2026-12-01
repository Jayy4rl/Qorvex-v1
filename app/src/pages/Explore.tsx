import { useNavigate } from 'react-router-dom';
import { useDeployment, useVaults } from '../lib/hooks';
import { bps, ethUsdFromTick, pair, pctOf, short, usd, alpha } from '../lib/format';
import { Stat, TierBadge } from '../components/ui';

export function Explore() {
  const d = useDeployment();
  const { data: vaults, isLoading } = useVaults();
  const nav = useNavigate();
  const p = pair(d);
  const total = (vaults ?? []).reduce((a, v) => a + (v.tvl as bigint), 0n);
  const ethUsd = vaults?.[0] ? ethUsdFromTick(d, vaults[0].spotTick) : 3000;
  const beating = (vaults ?? []).filter((v) => (v.alphaIndex as bigint) > 10n ** 18n).length;
  return (
    <>
      <h1>Explore curated vaults</h1>
      <p className="sub">
        Every vault runs under a published, hook-enforced mandate. Sorted by alpha over HODL, not APR, so a rising market can’t dress up a weak
        curator.
      </p>
      <div className="grid g4" style={{ margin: '18px 0' }}>
        <Stat k="Curated TVL" v={usd(d, total, ethUsd)} s={`${vaults?.length ?? 0} vaults`} />
        <Stat k="Vaults beating HODL" v={vaults?.length ? `${beating}/${vaults.length}` : '—'} s="alpha index E above 1.0" />
        <Stat k="ETH / USD" v={`$${ethUsd.toLocaleString('en-US', { maximumFractionDigits: 0 })}`} s="Qorvex pool spot" />
        <Stat k="Fees" v="Alpha only" s="0% management · 0% deposit/withdraw" />
      </div>
      <div className="card" style={{ padding: 0, overflowX: 'auto' }}>
        <table>
          <thead>
            <tr>
              <th>Vault</th>
              <th>Curator</th>
              <th>Passport</th>
              <th>Alpha 30d</th>
              <th>Alpha 90d</th>
              <th>Since inception</th>
              <th>Max drawdown</th>
              <th>TVL / capacity</th>
              <th>Perf. fee</th>
              <th>Classes</th>
              <th>Price guard</th>
            </tr>
          </thead>
          <tbody>
            {isLoading && (
              <tr>
                <td colSpan={11} className="empty">Loading vaults…</td>
              </tr>
            )}
            {vaults?.length === 0 && (
              <tr>
                <td colSpan={11} className="empty">No vaults yet. Curators launch one from the console.</td>
              </tr>
            )}
            {vaults?.map((v) => (
              <tr key={v.address} className="click" onClick={() => nav(`/vault/${v.address}`)}>
                <td>
                  <div style={{ fontWeight: 650 }}>{v.name}</div>
                  <div className="muted" style={{ fontSize: 12 }}>
                    {p.label} · {(v.poolKey.fee / 10000).toFixed(2)}%
                  </div>
                </td>
                <td className="mono">{short(v.curator)}</td>
                <td>
                  <TierBadge tier={v.tier} />
                </td>
                <td className={(v.alphaBps.d30 ?? 0) >= 0 ? 'pos' : 'neg'}>{bps(v.alphaBps.d30)}</td>
                <td className={(v.alphaBps.d90 ?? 0) >= 0 ? 'pos' : 'neg'}>{bps(v.alphaBps.d90)}</td>
                <td className={(v.alphaBps.inception ?? 0) >= 0 ? 'pos' : 'neg'}>
                  {bps(v.alphaBps.inception)} <span className="muted">E {alpha(v.alphaIndex)}</span>
                </td>
                <td>{bps(-v.maxDrawdownBps)}</td>
                <td>
                  {usd(d, v.tvl, ethUsd)} <span className="muted">/ {usd(d, v.cap, ethUsd)}</span>
                  <div style={{ height: 4, background: 'var(--panel-2)', borderRadius: 4, marginTop: 4 }}>
                    <div style={{ width: `${Math.min(100, pctOf(v.tvl, v.cap))}%`, height: 4, background: 'var(--accent)', borderRadius: 4 }} />
                  </div>
                </td>
                <td>{(v.mandate.performanceFeeBps / 100).toFixed(0)}% of alpha</td>
                <td>{v.shareClasses.join(', ')}</td>
                <td>
                  {v.consensus.ok ? (
                    <span className="badge ok">agree</span>
                  ) : (
                    <span className="badge warn" title={v.consensusReason}>
                      {v.consensusReason}
                    </span>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}
