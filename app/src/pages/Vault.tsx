import { useState } from 'react';
import { useParams, Link } from 'react-router-dom';
import { useAccount, useReadContract, useSignTypedData, useBlock } from 'wagmi';
import { useQuery } from '@tanstack/react-query';
import { erc20Abi, maxUint256, type Address } from 'viem';
import { QorvexVaultAbi, PriceGuardAbi, parseUnits, value } from '@qorvex/sdk';
import { useDeployment, useLedger, useVault, useVaultIntents } from '../lib/hooks';
import { alpha, ago, bps, dateTime, ethUsdFromTick, fmt, pair, short, usd } from '../lib/format';
import { RangeBar, Sparkline, Stat, TierBadge, useTx, useToast, errorText, useEnsureChain } from '../components/ui';
import { api } from '../lib/api';
import { ClassesPanel, MaintenancePanel, VotingPanel } from '../components/VaultExtras';

const PERMIT2_TYPES = {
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
} as const;

function DepositPanel({ v }: { v: any }) {
  const d = useDeployment();
  const p = pair(d);
  const { address } = useAccount();
  const { run, busy } = useTx();
  const toast = useToast();
  const { signTypedDataAsync } = useSignTypedData();
  const ensureChain = useEnsureChain();
  const [mode, setMode] = useState<'pro' | 'zap'>('pro');
  const [a0, setA0] = useState('1');
  const [a1, setA1] = useState('3000');
  const [zapToken, setZapToken] = useState<0 | 1>(1);
  const max0 = parseUnits(a0 || '0', p.t0.decimals);
  const max1 = parseUnits(a1 || '0', p.t1.decimals);
  const quote = useReadContract({
    address: v.address,
    abi: QorvexVaultAbi,
    functionName: 'quoteDeposit',
    args: [max0, max1, 0n, 0],
    query: { enabled: mode === 'pro' && max0 + max1 > 0n, refetchInterval: 5000 },
  });
  const allowance = (token: Address, spender: Address) =>
    // eslint-disable-next-line react-hooks/rules-of-hooks
    useReadContract({ address: token, abi: erc20Abi, functionName: 'allowance', args: [address!, spender], query: { enabled: !!address, refetchInterval: 5000 } });
  const p2a0 = allowance(p.t0.address, d.permit2);
  const p2a1 = allowance(p.t1.address, d.permit2);
  const va0 = allowance(p.t0.address, v.address);
  const va1 = allowance(p.t1.address, v.address);
  const q = quote.data as readonly [bigint, bigint, bigint, bigint] | undefined;

  const depositPermit2 = async () => {
    if (!q) return;
    for (const [t, al] of [[p.t0, p2a0], [p.t1, p2a1]] as const) {
      if (((al.data as bigint | undefined) ?? 0n) < (t === p.t0 ? max0 : max1)) {
        await run(`Approve ${t.symbol} for Permit2 (one-time)`, { address: t.address, abi: erc20Abi, functionName: 'approve', args: [d.permit2, maxUint256] });
      }
    }
    const nonce = BigInt(Math.floor(Math.random() * 2 ** 48));
    const deadline = BigInt(Math.floor(Date.now() / 1000) + 3600);
    const permit = {
      permitted: [
        { token: p.t0.address, amount: max0 },
        { token: p.t1.address, amount: max1 },
      ],
      spender: v.address as Address,
      nonce,
      deadline,
    };
    try {
      await ensureChain();
      const sig = await signTypedDataAsync({ domain: { name: 'Permit2', chainId: d.chainId, verifyingContract: d.permit2 }, types: PERMIT2_TYPES, primaryType: 'PermitBatchTransferFrom', message: permit });
      const minShares = (q[0] * 995n) / 1000n;
      await run('Deposit', { address: v.address, abi: QorvexVaultAbi, functionName: 'depositWithPermit2', args: [max0, max1, minShares, 0, address!, permit, sig] });
    } catch (e) {
      toast(`Signature failed: ${errorText(e)}`, true);
    }
  };

  const zap = async () => {
    const amt0 = zapToken === 0 ? max0 : 0n;
    const amt1 = zapToken === 1 ? max1 : 0n;
    const t = zapToken === 0 ? p.t0 : p.t1;
    const al = (zapToken === 0 ? va0 : va1).data as bigint | undefined;
    if ((al ?? 0n) < amt0 + amt1) await run(`Approve ${t.symbol}`, { address: t.address, abi: erc20Abi, functionName: 'approve', args: [v.address, amt0 + amt1] });
    await run('Zap deposit', { address: v.address, abi: QorvexVaultAbi, functionName: 'zapDeposit', args: [amt0, amt1, 0n, address!] });
  };

  return (
    <div className="card">
      <div className="spread">
        <h2>Deposit</h2>
        <div className="tabs" style={{ margin: 0, border: 'none' }}>
          <button className={mode === 'pro' ? 'on' : ''} onClick={() => setMode('pro')}>Both tokens</button>
          <button className={mode === 'zap' ? 'on' : ''} onClick={() => setMode('zap')}>One token (zap)</button>
        </div>
      </div>
      <div className="field" style={{ marginBottom: 8 }}>
        <label>Share class</label>
        <select defaultValue="0">
          <option value="0">Standard — pro-rata exposure (release 1)</option>
          <option disabled>Senior / junior tranches — release 3</option>
          <option disabled>Verified senior (Coinbase Verified) — release 3</option>
          <option disabled>Hedged (Panoptic) — release 3</option>
        </select>
      </div>
      {mode === 'pro' ? (
        <>
          <div className="grid g2">
            <div className="field"><label>{p.t0.symbol} (max)</label><input value={a0} onChange={(e) => setA0(e.target.value)} /></div>
            <div className="field"><label>{p.t1.symbol} (max)</label><input value={a1} onChange={(e) => setA1(e.target.value)} /></div>
          </div>
          <div className="kv" style={{ margin: '12px 0' }}>
            {quote.error || quote.failureReason ? (
              <><div className="k">Quote</div><div className="v neg">{errorText(quote.error ?? quote.failureReason)}</div></>
            ) : q ? (
              <>
                <div className="k">You deposit</div>
                <div className="v">{fmt(q[1], p.t0.decimals)} {p.t0.symbol} + {fmt(q[2], p.t1.decimals)} {p.t1.symbol}</div>
                <div className="k">Shares minted</div>
                <div className="v">{fmt(q[0], 18, 4)}</div>
                <div className="k">Priced at</div>
                <div className="v">reference price (TWAP checked against Chainlink)</div>
              </>
            ) : (
              <><div className="k">Quote</div><div className="v muted">…</div></>
            )}
          </div>
          <p className="muted" style={{ fontSize: 12 }}>The vault takes its own token mix (rounded in the vault’s favour) and refunds the rest. Your mix is added to your HODL benchmark.</p>
          <button className="btn primary" disabled={!address || !q || busy} onClick={depositPermit2}>Sign once with Permit2 &amp; deposit</button>
        </>
      ) : (
        <>
          <div className="grid g2">
            <div className="field">
              <label>Token</label>
              <select value={zapToken} onChange={(e) => setZapToken(Number(e.target.value) as 0 | 1)}>
                <option value={0}>{p.t0.symbol}</option>
                <option value={1}>{p.t1.symbol}</option>
              </select>
            </div>
            <div className="field">
              <label>Amount</label>
              <input value={zapToken === 0 ? a0 : a1} onChange={(e) => (zapToken === 0 ? setA0(e.target.value) : setA1(e.target.value))} />
            </div>
          </div>
          <p className="muted" style={{ fontSize: 12, margin: '12px 0' }}>Part of your deposit is swapped to the vault’s ratio through the pool inside one PoolManager unlock, with slippage bounded against the reference price.</p>
          <button className="btn primary" disabled={!address || busy} onClick={zap}>Approve &amp; zap deposit</button>
        </>
      )}
    </div>
  );
}

function WithdrawPanel({ v }: { v: any }) {
  const d = useDeployment();
  const p = pair(d);
  const { address } = useAccount();
  const { run, busy } = useTx();
  const [amt, setAmt] = useState('');
  const [zap, setZap] = useState(0);
  const bal = useReadContract({ address: v.address, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [address!], query: { enabled: !!address, refetchInterval: 4000 } });
  const sane = useReadContract({ address: d.priceGuard, abi: PriceGuardAbi, functionName: 'spotTwap', args: [v.poolKey, 200, v.mandate.twapWindow], query: { refetchInterval: 4000 } });
  const shares = amt ? parseUnits(amt, 18) : 0n;
  const instant = v.liquidity === 0n || (sane.data as any)?.[0] === true;
  const estValue = v.totalSupply > 0n ? ((v.vaultValue as bigint) * shares) / v.totalSupply : 0n;
  const ethUsd = ethUsdFromTick(d, v.spotTick);
  return (
    <div className="card">
      <h2>Withdraw</h2>
      <div className="field">
        <label>Shares <span className="muted">(balance {bal.data !== undefined ? fmt(bal.data as bigint, 18) : '—'})</span></label>
        <div className="row" style={{ flexWrap: 'nowrap' }}>
          <input value={amt} placeholder="0.0" onChange={(e) => setAmt(e.target.value)} />
          <button className="btn sm" onClick={() => setAmt(bal.data !== undefined ? fmt(bal.data as bigint, 18, 18).replace(/,/g, '') : '')}>Max</button>
        </div>
      </div>
      <div className="field" style={{ marginTop: 8 }}>
        <label>Receive</label>
        <select value={zap} onChange={(e) => setZap(Number(e.target.value))}>
          <option value={0}>Both tokens (in kind)</option>
          <option value={1}>All {p.t0.symbol} (zap)</option>
          <option value={2}>All {p.t1.symbol} (zap)</option>
        </select>
      </div>
      <div className="kv" style={{ margin: '12px 0' }}>
        <div className="k">Estimated value</div>
        <div className="v">{usd(d, estValue, ethUsd)}</div>
        <div className="k">Path</div>
        <div className="v">{instant ? <span className="badge ok">instant</span> : <span className="badge warn">queued ahead of curator capital</span>}</div>
      </div>
      {!instant && zap !== 0 && <p className="warnbox">Queued exits pay in kind; choose “Both tokens”.</p>}
      <p className="muted" style={{ fontSize: 12 }}>Withdrawals never depend on the oracle, a paused curator or a queued mandate change. If the pool price is away from its TWAP your exit is queued and served before any curator capital.</p>
      <button
        className="btn primary"
        disabled={!address || shares === 0n || busy || (!instant && zap !== 0)}
        onClick={() => run('Withdraw', { address: v.address, abi: QorvexVaultAbi, functionName: 'requestWithdraw', args: [shares, 0, address!, zap, 0n, 0n] })}
      >
        Withdraw
      </button>
    </div>
  );
}

function Queue({ v }: { v: any }) {
  const { address } = useAccount();
  const { run, busy } = useTx();
  const { data } = useQuery({ queryKey: ['queue', v.address], queryFn: () => api<any[]>(`/vaults/${v.address}/queue`), refetchInterval: 5000 });
  const rows = (data ?? []).filter((r) => !r.claimed);
  if (!rows.length && v.pendingSeniorShares === 0n && v.pendingJuniorShares === 0n) return null;
  return (
    <div className="card">
      <div className="spread">
        <h2>Exit queue</h2>
        <button className="btn sm" disabled={busy} onClick={() => run('Process queue', { address: v.address, abi: QorvexVaultAbi, functionName: 'processQueue' })}>Process queue</button>
      </div>
      <table>
        <thead><tr><th>Request</th><th>Owner</th><th>Shares</th><th>Class</th><th>Status</th><th /></tr></thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.requestId}>
              <td>#{r.requestId}</td>
              <td className="mono">{short(r.owner)}{address && r.owner.toLowerCase() === address.toLowerCase() ? ' (you)' : ''}</td>
              <td>{fmt(BigInt(r.shares), 18)}</td>
              <td>{r.junior ? <span className="badge warn">curator (junior)</span> : <span className="badge info">depositor</span>}</td>
              <td>{r.processed ? <span className="badge ok">claimable</span> : <span className="badge">waiting for liquidity</span>}</td>
              <td>{r.processed && <button className="btn sm primary" disabled={busy} onClick={() => run(`Claim #${r.requestId}`, { address: v.address, abi: QorvexVaultAbi, functionName: 'claim', args: [BigInt(r.requestId)] })}>Claim</button>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function VaultPage() {
  const { addr } = useParams();
  const d = useDeployment();
  const p = pair(d);
  const { data: v, error } = useVault(addr);
  const { data: ledger } = useLedger(addr);
  const { data: intents } = useVaultIntents(addr);
  const { data: block } = useBlock({ watch: true });
  if (error) return <p className="warnbox">{String(error)}</p>;
  if (!v) return <div className="muted">Loading vault…</div>;
  const ethUsd = ethUsdFromTick(d, v.spotTick);
  const price = v.consensus.ok ? v.consensus.refSqrtPriceX96 : v.sqrtPriceX96;
  const now = Number(block?.timestamp ?? 0n);
  const frozen = Number(v.frozenUntil) > now;
  const hodlNow = v.basketValue as bigint;
  const pts = (ledger ?? []).filter((l) => l.priceOk).map((l) => ({ x: l.ts, y: Number(BigInt(l.alpha)) / 1e18 }));
  return (
    <>
      <div className="spread">
        <div>
          <h1>{v.name} <span className="muted" style={{ fontWeight: 400 }}>· {p.label}</span></h1>
          <p className="sub row">
            curated by <Link to={`/curator?c=${v.curator}`} className="mono">{short(v.curator)}</Link> <TierBadge tier={v.tier} />
            {frozen && <span className="badge bad">curator frozen until {dateTime(v.frozenUntil)}</span>}
            {v.consensus.ok ? <span className="badge ok">prices agree</span> : <span className="badge warn">{v.consensusReason}</span>}
          </p>
        </div>
        <span className="mono muted">{v.address}</span>
      </div>
      <div className="grid g4" style={{ margin: '16px 0' }}>
        <Stat k="TVL" v={usd(d, v.tvl, ethUsd)} s={`capacity ${usd(d, v.cap, ethUsd)}`} />
        <Stat k="Alpha index E" v={alpha(v.alphaIndex)} s={`vault ${usd(d, v.vaultValue, ethUsd)} vs HODL ${usd(d, hodlNow, ethUsd)}`} tone={v.alphaIndex >= 10n ** 18n ? 'pos' : 'neg'} />
        <Stat k="High-water mark" v={alpha(v.highWaterMark)} s="fees only on E above this" />
        <Stat k="Epoch" v={String(v.epoch)} s={`${v.rebalancesThisEpoch}/${v.mandate.maxRebalancesPerEpoch} rebalances · ${v.rejectionsThisEpoch} rejected`} />
      </div>
      <div className="grid g5">
        <div className="grid">
          <div className="card">
            <h2>Position</h2>
            <RangeBar lower={v.tickLower} upper={v.tickUpper} spot={v.spotTick} refTick={v.consensus.twapTick} oracle={v.consensus.oracleTick} liquidity={v.liquidity} />
            <div className="grid g3" style={{ marginTop: 12 }}>
              <div className="stat"><div className="k">Idle {p.t0.symbol}</div><div>{fmt(v.idle0, p.t0.decimals)}</div></div>
              <div className="stat"><div className="k">Idle {p.t1.symbol}</div><div>{fmt(v.idle1, p.t1.decimals)}</div></div>
              <div className="stat"><div className="k">Curator bond</div><div>{v.totalSupply > 0n ? ((Number(v.bondShares) / Number(v.totalSupply)) * 100).toFixed(2) : 0}% of shares</div></div>
            </div>
          </div>
          <div className="card">
            <h2>Alpha vs HODL</h2>
            <Sparkline points={pts} baseline={1} />
            <p className="muted" style={{ fontSize: 12 }}>E = vault value ÷ value of the tokens depositors would hold had they never deposited, both at the same reference price. Market moves cancel out.</p>
          </div>
          <div className="card">
            <h2>Mandate</h2>
            <ul className="list">{v.mandateText.map((t: string) => <li key={t}>{t}</li>)}</ul>
            {v.changes.filter((c: any) => c.status === 'queued').map((c: any) => (
              <p key={c.id} className="warnbox" style={{ marginTop: 10 }}>Change #{c.id} ({['mandate', 'curator key', 'curator replacement'][Number(c.kind)]}) executes after {dateTime(c.eta)}. You can withdraw at any time before then.</p>
            ))}
          </div>
          <VotingPanel v={v} />
          <ClassesPanel v={v} />
          <div className="card" style={{ overflowX: 'auto' }}>
            <h2>Executed intents</h2>
            <table>
              <thead><tr><th>When</th><th>Nonce</th><th>Range</th><th>Moved</th><th>Swap</th><th>Cost</th><th>Submitter</th></tr></thead>
              <tbody>
                {(intents?.executed ?? []).map((e: any) => e.name === 'IntentExecuted' ? (
                  <tr key={e.id}>
                    <td>{ago(e.ts)}</td>
                    <td className="mono">{String(e.args.nonce).slice(0, 10)}</td>
                    <td>[{e.args.tickLower}, {e.args.tickUpper}]</td>
                    <td>{(Number(e.args.movedBps) / 100).toFixed(1)}%</td>
                    <td>{e.args.swapIn === '0' ? '—' : `${fmt(BigInt(e.args.swapIn), e.args.zeroForOne ? p.t0.decimals : p.t1.decimals)} ${e.args.zeroForOne ? p.t0.symbol : p.t1.symbol}`}</td>
                    <td>{usd(d, BigInt(e.args.cost), ethUsd)}</td>
                    <td className="mono">{short(e.args.submitter)}</td>
                  </tr>
                ) : (
                  <tr key={e.id}><td>{ago(e.ts)}</td><td className="mono">{String(e.args.nonce).slice(0, 10)}</td><td colSpan={5}><span className="badge bad">rejected by mandate</span></td></tr>
                ))}
                {!intents?.executed?.length && <tr><td colSpan={7} className="empty">No rebalances yet.</td></tr>}
              </tbody>
            </table>
          </div>
        </div>
        <div className="grid" style={{ alignContent: 'start' }}>
          <DepositPanel v={v} />
          <WithdrawPanel v={v} />
          <Queue v={v} />
          <MaintenancePanel v={v} ledger={ledger} />
          {d.collateralOracle && (
            <div className="card">
              <h3>Borrow against your shares</h3>
              <p className="muted">Vault shares are Morpho Blue collateral, priced by the CollateralOracle at the guarded reference price minus a haircut.</p>
              <Link className="btn" to="/lend">Open lending</Link>
            </div>
          )}
          <div className="card">
            <h3>Ledger</h3>
            <div className="kv">
              <div className="k">HODL basket</div><div className="v">{fmt(v.basket0, p.t0.decimals)} {p.t0.symbol} + {fmt(v.basket1, p.t1.decimals)} {p.t1.symbol}</div>
              <div className="k">Basket value</div><div className="v">{usd(d, value(v.basket0, v.basket1, price), ethUsd)}</div>
              <div className="k">Peak E</div><div className="v">{alpha(v.peakAlpha)}</div>
              <div className="k">Checkpoints</div><div className="v">{ledger?.length ?? 0}</div>
            </div>
          </div>
        </div>
      </div>
    </>
  );
}
