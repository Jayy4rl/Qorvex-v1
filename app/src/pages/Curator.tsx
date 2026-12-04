import { useEffect, useMemo, useState } from 'react';
import { useSearchParams, Link } from 'react-router-dom';
import { useAccount, usePublicClient, useSignTypedData, useBlock, useReadContract } from 'wagmi';
import { useQuery } from '@tanstack/react-query';
import { erc20Abi, type Address, type Hex } from 'viem';
import {
  QorvexVaultAbi,
  QorvexRegistryAbi,
  VaultFactoryAbi,
  alignTick,
  backtestMandate,
  defaultEthUsdcMandate,
  describeMandate,
  diffMandate,
  intentDomain,
  INTENT_TYPES,
  TIP_TYPES,
  intentDigest,
  ShareClassFactoryAbi,
  parseUnits,
  preflightIntent,
  priceFromTick,
  randomNonce,
  readPoolLiquidity,
  readSlot0,
  serializeIntent,
  type Mandate,
  type PricePoint,
  type RebalanceIntent,
} from '@qorvex/sdk';
import { encodeAbiParameters, keccak256, parseAbiParameters } from 'viem';
import { api } from '../lib/api';
import { useDeployment, useLedger, usePassport, useVault, useVaults } from '../lib/hooks';
import { alpha, ago, bps, dateTime, ethUsdFromTick, fmt, pair, short, usd } from '../lib/format';
import { Check, RangeBar, Sparkline, Stat, TierBadge, useToast, useTx, errorText, useEnsureChain } from '../components/ui';
import { ZodiacDesk } from './Zodiac';
import { TrackRecord } from './Brevis';

const ZERO = '0x0000000000000000000000000000000000000000';
const pctToTicks = (pct: number) => Math.round(Math.log(1 + pct / 100) / Math.log(1.0001));
const ticksToPct = (t: number) => ((1.0001 ** t - 1) * 100).toFixed(2);

function poolIdOf(k: { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address }): Hex {
  return keccak256(encodeAbiParameters(parseAbiParameters('address, address, uint24, int24, address'), [k.currency0, k.currency1, k.fee, k.tickSpacing, k.hooks]));
}

// ------------------------------------------------------------------ strategy desk

function StrategyDesk({ vaultAddr }: { vaultAddr: string }) {
  const d = useDeployment();
  const p = pair(d);
  const { address } = useAccount();
  const client = usePublicClient();
  const { data: v } = useVault(vaultAddr);
  const { data: block } = useBlock({ watch: true });
  const { signTypedDataAsync } = useSignTypedData();
  const ensureChain = useEnsureChain();
  const toast = useToast();
  const { run, busy } = useTx();
  const [halfPct, setHalfPct] = useState(3);
  const [centreOffset, setCentreOffset] = useState(0);
  const [slip, setSlip] = useState(30);
  const [signed, setSigned] = useState<{ intent: RebalanceIntent; signature: Hex; tipShares?: bigint; tipSignature?: Hex } | null>(null);
  const [tip, setTip] = useState('');
  const tipEscrow = useReadContract({ address: vaultAddr as Address, abi: QorvexVaultAbi, functionName: 'tipShares', query: { refetchInterval: 6000 } });
  const venueKey = { currency0: d.token0, currency1: d.token1, fee: d.poolFee, tickSpacing: d.tickSpacing, hooks: ZERO as Address };
  const venue = useQuery({
    queryKey: ['venue'],
    queryFn: async () => {
      const id = poolIdOf(venueKey);
      const s = await readSlot0(client as any, d.poolManager, id);
      const l = await readPoolLiquidity(client as any, d.poolManager, id);
      return { sqrtPriceX96: s.sqrtPriceX96, liquidity: l, fee: d.poolFee };
    },
    refetchInterval: 5000,
  });
  const now = Number(block?.timestamp ?? 0n);
  const intent = useMemo<RebalanceIntent | null>(() => {
    if (!v) return null;
    const ref = v.consensus.ok ? v.consensus.refTick : v.spotTick;
    const s = v.poolKey.tickSpacing;
    const half = Math.max(s, alignTick(pctToTicks(halfPct), s));
    const c = alignTick(ref + centreOffset, s);
    return {
      vault: v.address,
      poolId: v.poolId,
      tickLower: c - half,
      tickUpper: c + half,
      maxSlippageBps: slip,
      minFeeOutBps: 0,
      validAfter: BigInt(now),
      validUntil: BigInt(now + 1800),
      nonce: 0n,
    };
  }, [v, halfPct, centreOffset, slip, now]);
  const pf = useMemo(() => (v && intent && venue.data ? preflightIntent(intent, v, now, venue.data) : null), [v, intent, venue.data, now]);
  if (!v || !intent) return <div className="muted">Loading…</div>;
  const isKey = address?.toLowerCase() === v.curatorKey.toLowerCase();
  const ethUsd = ethUsdFromTick(d, v.spotTick);
  const nextAllowed = Number(v.lastRebalanceAt) + v.mandate.minRebalanceInterval;

  const sign = async () => {
    const i = { ...intent, nonce: randomNonce() };
    try {
      await ensureChain();
      const signature = await signTypedDataAsync({ domain: intentDomain(d.chainId, d.intentVerifier), types: INTENT_TYPES, primaryType: 'RebalanceIntent', message: i });
      const tipShares = tip ? parseUnits(tip, 18) : 0n;
      const tipSignature = tipShares > 0n
        ? await signTypedDataAsync({ domain: intentDomain(d.chainId, d.intentVerifier), types: TIP_TYPES, primaryType: 'TipAuthorization', message: { intentDigest: intentDigest(d.chainId, d.intentVerifier, i), tipShares } })
        : undefined;
      setSigned({ intent: i, signature, tipShares, tipSignature });
      toast('Intent signed (EIP-712). Post it to the relay or submit it yourself.');
    } catch (e) {
      toast(`Signing failed: ${errorText(e)}`, true);
    }
  };
  const post = async () => {
    if (!signed) return;
    try {
      await api('/intents', {
        method: 'POST',
        body: JSON.stringify({ intent: serializeIntent(signed.intent), signature: signed.signature, tip: signed.tipShares ? String(signed.tipShares) : undefined, tipSignature: signed.tipSignature }),
      });
      toast('Posted to the intent relay (and mirrored to the on-chain IntentBoard for Reactive submitters)');
      setSigned(null);
    } catch (e) {
      toast(`Relay rejected: ${errorText(e)}`, true);
    }
  };
  const submit = async () => {
    if (!signed) return;
    if (signed.tipShares && signed.tipSignature) {
      await run('Execute intent (claim tip)', { address: v.address, abi: QorvexVaultAbi, functionName: 'executeIntentWithOptions', args: [signed.intent, signed.signature, 0n, signed.tipShares, signed.tipSignature] });
    } else {
      await run('Execute intent', { address: v.address, abi: QorvexVaultAbi, functionName: 'executeIntent', args: [signed.intent, signed.signature] });
    }
    setSigned(null);
  };

  return (
    <div className="grid g5">
      <div className="grid" style={{ alignContent: 'start' }}>
        <div className="grid g4">
          <Stat k="Spot tick" v={String(v.spotTick)} s={`TWAP ${v.consensus.twapTick} · Chainlink ${v.consensus.oracleTick} · ${v.consensus.ok ? 'agree' : v.consensusReason}`} />
          <Stat k="TVL" v={usd(d, v.tvl, ethUsd)} s={`E ${alpha(v.alphaIndex)}`} />
          <Stat k="Rebalances left" v={`${v.mandate.maxRebalancesPerEpoch - v.rebalancesThisEpoch}`} s={`move budget ${((v.mandate.maxMovePerEpochBps - v.movedBpsThisEpoch) / 100).toFixed(0)}% left`} />
          <Stat k="Next allowed" v={v.lastRebalanceAt === 0n || now >= nextAllowed ? 'now' : ago(2 * now - nextAllowed).replace(' ago', '')} s={`min interval ${v.mandate.minRebalanceInterval / 60}m`} />
        </div>
        <div className="card">
          <h2>Live position</h2>
          <RangeBar lower={v.tickLower} upper={v.tickUpper} spot={v.spotTick} refTick={v.consensus.twapTick} oracle={v.consensus.oracleTick} liquidity={v.liquidity} />
          <div className="kv" style={{ marginTop: 12 }}>
            <div className="k">Inventory (idle)</div>
            <div className="v">{fmt(v.idle0, p.t0.decimals)} {p.t0.symbol} · {fmt(v.idle1, p.t1.decimals)} {p.t1.symbol}</div>
            <div className="k">Current range</div>
            <div className="v">{v.liquidity > 0n ? `[${v.tickLower}, ${v.tickUpper}] ±${ticksToPct((v.tickUpper - v.tickLower) / 2)}%` : 'not deployed'}</div>
          </div>
        </div>
        <div className="card">
          <h2>Propose a range</h2>
          <div className="grid g3">
            <div className="field"><label>Half width (±%)</label><input type="number" step="0.25" value={halfPct} onChange={(e) => setHalfPct(Number(e.target.value))} /><span className="hint">mandate: ±{ticksToPct(v.mandate.minWidthTicks / 2)}% … ±{ticksToPct(v.mandate.maxWidthTicks / 2)}%</span></div>
            <div className="field"><label>Centre offset (ticks)</label><input type="number" step={v.poolKey.tickSpacing} value={centreOffset} onChange={(e) => setCentreOffset(Number(e.target.value))} /><span className="hint">from the reference price</span></div>
            <div className="field"><label>Max slippage (bps)</label><input type="number" value={slip} onChange={(e) => setSlip(Number(e.target.value))} /><span className="hint">≤ {v.mandate.priceToleranceBps} bps</span></div>
          </div>
          <div style={{ marginTop: 12 }}>
            <RangeBar lower={intent.tickLower} upper={intent.tickUpper} spot={v.spotTick} refTick={v.consensus.twapTick} oracle={v.consensus.oracleTick} liquidity={1n} />
          </div>
        </div>
      </div>
      <div className="grid" style={{ alignContent: 'start' }}>
        <div className="card">
          <div className="spread"><h2>Pre-flight</h2>{pf && (pf.ok ? <span className="badge ok">passes mandate</span> : <span className="badge bad">would be rejected</span>)}</div>
          {pf?.checks.map((c) => <Check key={c.rule} pass={c.pass} rule={c.rule} detail={c.detail} />)}
          {pf && (
            <div className="kv" style={{ marginTop: 10 }}>
              <div className="k">Swap</div>
              <div className="v">{pf.estimate.swapAmountIn === 0n ? '—' : `${fmt(pf.estimate.swapAmountIn, pf.estimate.swapZeroForOne ? p.t0.decimals : p.t1.decimals)} ${pf.estimate.swapZeroForOne ? p.t0.symbol : p.t1.symbol}${pf.estimate.swapCapped ? ' (capped by depth)' : ''}`}</div>
              <div className="k">Estimated cost</div>
              <div className="v">{usd(d, pf.estimate.estCost, ethUsd)} (cap {usd(d, pf.estimate.costCap, ethUsd)})</div>
              <div className="k">Liquidity moved</div>
              <div className="v">{(Number(pf.estimate.movedBps) / 100).toFixed(1)}%</div>
            </div>
          )}
        </div>
        <div className="card">
          <h2>Sign &amp; submit</h2>
          {!isKey && <p className="warnbox">Connect the vault’s curator signing key ({short(v.curatorKey)}) to sign. It can stay cold: signing is off-chain and anyone can submit.</p>}
          <div className="row">
            <input style={{ maxWidth: 160 }} placeholder="submitter tip (shares)" value={tip} onChange={(e) => setTip(e.target.value)} />
            <span className="muted" style={{ fontSize: 12 }}>paid from your tip escrow ({fmt((tipEscrow.data as bigint | undefined) ?? 0n, 18, 4)} shares) to whoever executes it</span>
          </div>
          <div className="row" style={{ marginTop: 8 }}>
            <button className="btn primary" disabled={!isKey || busy} onClick={sign}>Sign intent (EIP-712)</button>
          </div>
          {signed && (
            <>
              <p className="mono" style={{ wordBreak: 'break-all', fontSize: 11 }}>{signed.signature}</p>
              <div className="row">
                <button className="btn" onClick={post}>Post to relay</button>
                <button className="btn primary" disabled={busy || !address} onClick={submit}>Submit directly</button>
              </div>
            </>
          )}
          <p className="muted" style={{ fontSize: 12, marginTop: 10 }}>Automated strategies use the SDK (<code>preflightIntent</code>, <code>signIntent</code>) to produce the same pre-checked intents for an HSM or Safe to sign.</p>
        </div>
        <RelayList vault={v.address} />
      </div>
    </div>
  );
}

function RelayList({ vault }: { vault: string }) {
  const { data } = useQuery({ queryKey: ['relay', vault], queryFn: () => api<any[]>(`/intents?vault=${vault}`), refetchInterval: 4000 });
  return (
    <div className="card">
      <h3>Relayed intents</h3>
      {(data ?? []).slice(0, 8).map((i) => (
        <div key={i.digest} className="check">
          <span className={`dot ${i.status === 'executed' ? 'ok' : i.status === 'pending' ? 'warn' : 'bad'}`} />
          <span className="mono">[{i.intent.tickLower}, {i.intent.tickUpper}]</span>
          <span className="muted">{i.status}{i.reason ? ` · ${i.reason}` : ''}</span>
          <span className="muted" style={{ marginLeft: 'auto' }}>{ago(i.created_at)}</span>
        </div>
      ))}
      {!data?.length && <div className="muted">Nothing relayed yet.</div>}
    </div>
  );
}

// ------------------------------------------------------------------ mandate builder + backtest + launch

function synthetic(startPrice: number, dailyVolume: number, days = 90): PricePoint[] {
  // Labelled synthetic series (GBM, ~55% annualised vol) used only when the pool has too little history.
  let seed = 42;
  const rnd = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);
  const out: PricePoint[] = [];
  let p = startPrice;
  const t0 = Math.floor(Date.now() / 1000) - days * 86400;
  const sigma = 0.55 / Math.sqrt(365 * 24);
  for (let h = 0; h < days * 24; h++) {
    const z = Math.sqrt(-2 * Math.log(rnd() + 1e-12)) * Math.cos(2 * Math.PI * rnd());
    p *= Math.exp(sigma * z - (sigma * sigma) / 2);
    out.push({ t: t0 + h * 3600, price: p, volume1: dailyVolume / 24 });
  }
  return out;
}

function MandateForm({ m, onChange }: { m: Mandate; onChange: (m: Mandate) => void }) {
  const f = (k: keyof Mandate, label: string, hint?: string, scale = 1) => (
    <div className="field">
      <label>{label}</label>
      <input type="number" value={Number(m[k]) / scale} onChange={(e) => onChange({ ...m, [k]: k === 'maxTvl' ? BigInt(Math.round(Number(e.target.value) * scale)) : Math.round(Number(e.target.value) * scale) } as Mandate)} />
      {hint && <span className="hint">{hint}</span>}
    </div>
  );
  return (
    <div className="grid g3">
      {f('minWidthTicks', 'Min width (ticks)', `±${ticksToPct(m.minWidthTicks / 2)}% · protocol min ±0.5%`)}
      {f('maxWidthTicks', 'Max width (ticks)', `±${ticksToPct(m.maxWidthTicks / 2)}%`)}
      {f('maxCenterOffsetBps', 'Centre band (bps of half width)')}
      {f('minRebalanceInterval', 'Min interval (minutes)', '≥ 10 minutes', 60)}
      {f('maxRebalancesPerEpoch', 'Max rebalances / epoch')}
      {f('maxMoveBps', 'Max liquidity moved / rebalance (bps)')}
      {f('maxMovePerEpochBps', 'Max moved / epoch (bps)')}
      {f('maxSwapBpsOfDepth', 'Max swap (bps of depth)')}
      {f('priceToleranceBps', 'Price tolerance (bps)', 'protocol max 200')}
      {f('twapWindow', 'TWAP window (minutes)', '10–60', 60)}
      {f('costAllowanceBps', 'Cost allowance (bps)')}
      {f('performanceFeeBps', 'Performance fee (bps of alpha)', 'protocol max 2000')}
      {f('minBondBps', 'Min bond (bps of TVL)', 'protocol min 200')}
      {f('maxDrawdownBps', 'Declared max drawdown (bps)')}
      {f('safeWidthTicks', 'Safe range width (ticks)')}
      {f('deadmanEpochs', 'Dead-man trigger (epochs)')}
      {f('epochLength', 'Epoch length (hours)', '1–7 days', 3600)}
      {f('timelock', 'Timelock (hours)', 'protocol min 24h', 3600)}
    </div>
  );
}

function Launch() {
  const d = useDeployment();
  const p = pair(d);
  const { address } = useAccount();
  const { run, busy } = useTx();
  const { data: vaults } = useVaults();
  const [m, setM] = useState<Mandate>(defaultEthUsdcMandate(d.tickSpacing, d.wethIsToken0 ? 5_000_000n * 10n ** 6n : 1700n * 10n ** 18n));
  const [key, setKey] = useState('');
  const [sentinel, setSentinel] = useState(d.sentinelModule);
  const [bond0, setBond0] = useState(d.wethIsToken0 ? '2' : '6000');
  const [bond1, setBond1] = useState(d.wethIsToken0 ? '6000' : '2');
  const [halfPct, setHalfPct] = useState(3);
  const [dailyVol, setDailyVol] = useState(150_000_000);
  const [share, setShare] = useState(5);
  const poolKey = { currency0: d.token0, currency1: d.token1, fee: d.poolFee, tickSpacing: d.tickSpacing, hooks: d.hook };
  const prices = useQuery({ queryKey: ['prices'], queryFn: () => api<any[]>(`/prices/${poolIdOf(poolKey)}`) });
  const spot = vaults?.[0]?.spotTick;
  const ethUsd = spot !== undefined ? ethUsdFromTick(d, spot) : 3000;
  const { series, isSynthetic } = useMemo(() => {
    const rows = prices.data ?? [];
    // Human prices (token1 per token0) and token1 volumes, so results read in dollars per $1M.
    const human = (tick: number) => priceFromTick(tick, p.t0.decimals, p.t1.decimals);
    if (rows.length >= 200) {
      const s = rows.map((r) => ({ t: r.ts, price: human(r.tick), volume1: Math.abs(Number(r.amount1)) / 10 ** p.t1.decimals }));
      return { series: s, isSynthetic: false };
    }
    return { series: synthetic(human(spot ?? 0), dailyVol), isSynthetic: true };
  }, [prices.data, spot, dailyVol, p.t0.decimals, p.t1.decimals]);
  const bt = useMemo(() => {
    try {
      return backtestMandate(series, m, { halfWidthTicks: pctToTicks(halfPct), poolFeePips: d.poolFee, venueFeePips: d.poolFee, liquidityShare: share / 100, initialValue: 1_000_000 });
    } catch {
      return null;
    }
  }, [series, m, halfPct, d.poolFee, share]);

  const create = async () => {
    const amt0 = parseUnits(bond0, p.t0.decimals);
    const amt1 = parseUnits(bond1, p.t1.decimals);
    // Approve exactly the bond, not an unlimited allowance: wallets flag unlimited approvals to new contracts.
    for (const [t, amt] of [[p.t0, amt0], [p.t1, amt1]] as const)
      if (amt > 0n) await run(`Approve ${t.symbol}`, { address: t.address, abi: erc20Abi, functionName: 'approve', args: [d.factory, amt] });
    await run('Create vault', {
      address: d.factory,
      abi: VaultFactoryAbi,
      functionName: 'createVault',
      args: [poolKey, m, (key || address) as Address, sentinel as Address, m.performanceFeeBps, { amount0: amt0, amount1: amt1 }],
    });
  };

  return (
    <div className="grid">
      <div className="card">
        <h2>1 · Build the mandate</h2>
        <MandateForm m={m} onChange={setM} />
      </div>
      <div className="grid g2">
        <div className="card">
          <div className="spread">
            <h2>2 · Backtest</h2>
            {isSynthetic ? <span className="badge warn">synthetic 90-day series</span> : <span className="badge ok">{series.length} pool swaps</span>}
          </div>
          <div className="grid g3">
            <div className="field">
              <label>Strategy half width (±%)</label>
              <input type="number" value={halfPct} step="0.5" onChange={(e) => setHalfPct(Number(e.target.value))} />
            </div>
            <div className="field">
              <label>Pool volume / day</label>
              <input type="number" value={dailyVol} disabled={!isSynthetic} onChange={(e) => setDailyVol(Number(e.target.value))} />
            </div>
            <div className="field">
              <label>Share of in-range liquidity (%)</label>
              <input type="number" value={share} step="0.5" onChange={(e) => setShare(Number(e.target.value))} />
            </div>
          </div>
          {bt ? (
            <div className="kv" style={{ marginTop: 12 }}>
              <div className="k">Expected rebalances</div><div className="v">{bt.rebalances} ({bt.rejectedByMandate} blocked by mandate)</div>
              <div className="k">Rebalance cost</div><div className="v">${bt.costPaid.toFixed(0)} per $1M</div>
              <div className="k">Fees earned</div><div className="v">${bt.feesEarned.toFixed(0)} per $1M</div>
              <div className="k">Alpha index vs HODL</div><div className="v">{bt.alphaIndex.toFixed(4)}</div>
              <div className="k">Fee drag</div><div className="v">${bt.feeDrag.toFixed(0)} per $1M</div>
              <div className="k">Time in range</div><div className="v">{bt.timeInRangePct.toFixed(1)}%</div>
              <div className="k">Max drawdown of E</div><div className="v">{bt.maxDrawdownPct.toFixed(2)}%</div>
            </div>
          ) : (
            <div className="muted">Backtest unavailable.</div>
          )}
          {isSynthetic && <p className="muted" style={{ fontSize: 12 }}>This pool has too little swap history yet; on Base the console replays the pool’s last 90 days of swaps.</p>}
        </div>
        <div className="card">
          <h2>3 · Launch</h2>
          <div className="grid">
            <div className="field"><label>Curator signing key</label><input placeholder={address} value={key} onChange={(e) => setKey(e.target.value)} /><span className="hint">EOA, Safe or HSM-backed ERC-1271 signer. Defaults to your wallet.</span></div>
            <div className="field"><label>Sentinel</label><input value={sentinel} onChange={(e) => setSentinel(e.target.value as Address)} /><span className="hint">Protocol SentinelModule by default; a multisig or risk firm works too.</span></div>
            <div className="grid g2">
              <div className="field"><label>Bond {p.t0.symbol}</label><input value={bond0} onChange={(e) => setBond0(e.target.value)} /></div>
              <div className="field"><label>Bond {p.t1.symbol}</label><input value={bond1} onChange={(e) => setBond1(e.target.value)} /></div>
            </div>
            <p className="muted" style={{ fontSize: 12 }}>The bond is your vault’s first, junior shares (≥ {m.minBondBps / 100}% of TVL; capacity scales with it). The vault starts at the New passport tier.</p>
            <button className="btn primary" disabled={!address || busy} onClick={create}>Create vault &amp; publish mandate</button>
          </div>
        </div>
      </div>
      <div className="card">
        <h3>How depositors will read it</h3>
        <ul className="list">{describeMandate(m).map((t) => <li key={t}>{t}</li>)}</ul>
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ ledger + passport

function LedgerPassport({ vaultAddr }: { vaultAddr: string }) {
  const d = useDeployment();
  const { data: v } = useVault(vaultAddr);
  const { data: ledger } = useLedger(vaultAddr);
  const { data: pp } = usePassport(v?.curator);
  if (!v) return null;
  const ethUsd = ethUsdFromTick(d, v.spotTick);
  const pts = (ledger ?? []).filter((l) => l.priceOk).map((l) => ({ x: l.ts, y: Number(BigInt(l.alpha)) / 1e18 }));
  const tiers = pp?.tiers ?? [];
  const next = tiers[(pp?.tier ?? 0) + 1];
  return (
    <div className="grid g2">
      <div className="card">
        <h2>Ledger</h2>
        <Sparkline points={pts} baseline={1} />
        <table>
          <thead><tr><th>Epoch</th><th>E</th><th>HWM</th><th>Fee shares</th><th>TVL</th><th>Attestation</th></tr></thead>
          <tbody>
            {[...(ledger ?? [])].reverse().slice(0, 12).map((l) => (
              <tr key={l.epoch}>
                <td>{l.epoch}</td>
                <td>{l.priceOk ? alpha(BigInt(l.alpha)) : <span className="badge warn">oracle down</span>}</td>
                <td>{alpha(BigInt(l.hwm))}</td>
                <td>{fmt(BigInt(l.feeShares), 18)}</td>
                <td>{usd(d, BigInt(l.tvl), ethUsd)}</td>
                <td className="mono">{l.attestation && l.attestation !== '0x' + '0'.repeat(64) ? short(l.attestation) : '—'}</td>
              </tr>
            ))}
            {!ledger?.length && <tr><td colSpan={6} className="empty">The first checkpoint runs when epoch 0 ends.</td></tr>}
          </tbody>
        </table>
      </div>
      <div className="card">
        <div className="spread"><h2>Passport</h2>{pp && <TierBadge tier={pp.tier} />}</div>
        {pp && (
          <>
            <div className="kv">
              <div className="k">Attested epochs</div><div className="v">{pp.passport.epochs}</div>
              <div className="k">Avg epoch alpha (TVL-weighted)</div><div className="v">{bps(Number(pp.avgAlphaBps))}</div>
              <div className="k">Current drawdown</div><div className="v">{bps(-Number(pp.passport.currentDrawdownBps))}</div>
              <div className="k">Worst drawdown</div><div className="v">{bps(-Number(pp.passport.worstDrawdownBps))}</div>
              <div className="k">EAS schema</div><div className="v mono">{short(pp.schema)}</div>
            </div>
            {next && <p className="note" style={{ marginTop: 12 }}>Next tier <b>{next.name}</b>: {next.minEpochs} epochs, avg alpha ≥ {(Number(next.minAvgAlphaBps) / 100).toFixed(2)}%, drawdown ≤ {Number(next.maxDrawdownBps) / 100}% → capacity cap ${(Number(BigInt(next.cap) / 10n ** 18n)).toLocaleString()}.</p>}
            <h3 style={{ marginTop: 12 }}>EAS attestations</h3>
            {pp.attestations.slice(0, 8).map((a: any) => (
              <div key={a.id} className="check"><span className="dot ok" /><span>epoch {a.args.epoch}</span><span className="mono muted">{short(a.args.uid)}</span><span className="muted" style={{ marginLeft: 'auto' }}>{ago(a.ts)}</span></div>
            ))}
            {!pp.attestations.length && <div className="muted">None yet.</div>}
          </>
        )}
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ settings

function Settings({ vaultAddr }: { vaultAddr: string }) {
  const d = useDeployment();
  const { address } = useAccount();
  const { data: v } = useVault(vaultAddr);
  const { run, busy } = useTx();
  const [m, setM] = useState<Mandate | null>(null);
  const [newKey, setNewKey] = useState('');
  const [bondAmt, setBondAmt] = useState('');
  const { data: block } = useBlock({ watch: true });
  useEffect(() => {
    if (v && !m) setM(v.mandate);
  }, [v, m]);
  if (!v || !m) return null;
  const diff = diffMandate(v.mandate, m);
  const now = Number(block?.timestamp ?? 0n);
  const isCurator = address?.toLowerCase() === v.curator.toLowerCase();
  return (
    <div className="grid">
      {!isCurator && <p className="warnbox">Connect the curator operator account ({short(v.curator)}) to propose changes.</p>}
      <div className="card">
        <h2>Change the mandate</h2>
        <MandateForm m={m} onChange={setM} />
        {diff.entries.length > 0 && (
          <div style={{ marginTop: 12 }}>
            {diff.entries.map((e) => <Check key={e.field} pass={e.reducesRisk} rule={e.field} detail={`${e.from} → ${e.to} · ${e.reducesRisk ? 'risk-reducing' : 'needs timelock'}`} />)}
            <p className={diff.immediate ? 'note' : 'warnbox'} style={{ marginTop: 8 }}>{diff.immediate ? 'All changes reduce risk: they apply immediately.' : `Risk-increasing: queued for ${v.mandate.timelock / 3600}h; depositors are notified and can exit; the sentinel can veto.`}</p>
          </div>
        )}
        <button className="btn primary" style={{ marginTop: 12 }} disabled={!isCurator || busy || !diff.entries.length} onClick={() => run('Propose mandate', { address: d.registry, abi: QorvexRegistryAbi, functionName: 'proposeMandate', args: [v.address, m] })}>Propose</button>
      </div>
      <div className="card">
        <h2>Queued changes</h2>
        {v.changes.map((c: any) => (
          <div key={c.id} className="check">
            <span className={`dot ${c.status === 'executed' ? 'ok' : c.status === 'queued' ? 'warn' : 'bad'}`} />
            <span>#{c.id} {['mandate', 'curator key', 'curator replacement'][Number(c.kind)]}</span>
            <span className="muted">{c.status} · eta {dateTime(c.eta)}</span>
            {c.status === 'queued' && <button className="btn sm" style={{ marginLeft: 'auto' }} disabled={busy || !isCurator} onClick={() => run(`Cancel #${c.id}`, { address: d.registry, abi: QorvexRegistryAbi, functionName: 'cancelChange', args: [BigInt(c.id)] })}>Cancel</button>}
            {c.status === 'queued' && <button className="btn sm" disabled={busy || now < Number(c.eta)} onClick={() => run(`Execute #${c.id}`, { address: d.registry, abi: QorvexRegistryAbi, functionName: 'executeMandate', args: [BigInt(c.id)] })}>Execute</button>}
          </div>
        ))}
        {!v.changes.length && <div className="muted">No changes proposed.</div>}
      </div>
      <div className="grid g3">
        <div className="card">
          <h3>Rotate signing key</h3>
          <input placeholder="new key (EOA or ERC-1271)" value={newKey} onChange={(e) => setNewKey(e.target.value)} />
          <button className="btn" style={{ marginTop: 8 }} disabled={!isCurator || busy || !newKey} onClick={() => run('Rotate key', { address: d.registry, abi: QorvexRegistryAbi, functionName: 'setCuratorKey', args: [v.address, newKey as Address] })}>Queue rotation (timelocked)</button>
        </div>
        <div className="card">
          <h3>Heartbeat</h3>
          <p className="muted" style={{ fontSize: 12 }}>Last activity epoch {String(v.lastCuratorEpoch)}. After {v.mandate.deadmanEpochs} silent epochs anyone may widen to the safe range.</p>
          <button className="btn" disabled={busy || !address} onClick={() => run('Heartbeat', { address: v.address, abi: QorvexVaultAbi, functionName: 'heartbeat' })}>Send heartbeat</button>
        </div>
        <div className="card">
          <h3>Bond</h3>
          <p className="muted" style={{ fontSize: 12 }}>Bond: {fmt(v.bondShares, 18)} shares (junior; locked while depositor exits are pending).</p>
          <input placeholder="shares" value={bondAmt} onChange={(e) => setBondAmt(e.target.value)} />
          <div className="row" style={{ marginTop: 8 }}>
            <button className="btn" disabled={!isCurator || busy || !bondAmt} onClick={() => run('Post bond', { address: v.address, abi: QorvexVaultAbi, functionName: 'postBond', args: [parseUnits(bondAmt, 18)] })}>Post</button>
            <button className="btn" disabled={!isCurator || busy || !bondAmt} onClick={() => run('Withdraw bond', { address: v.address, abi: QorvexVaultAbi, functionName: 'withdrawBond', args: [parseUnits(bondAmt, 18)] })}>Withdraw</button>
          </div>
        </div>
      </div>
      <div className="grid g2">
        <TipEscrow v={v} isCurator={isCurator} />
        <ClassSetup v={v} isCurator={isCurator} />
      </div>
    </div>
  );
}

function TipEscrow({ v, isCurator }: { v: any; isCurator: boolean }) {
  const { run, busy } = useTx();
  const [amt, setAmt] = useState('');
  const escrow = useReadContract({ address: v.address, abi: QorvexVaultAbi, functionName: 'tipShares', query: { refetchInterval: 6000 } });
  return (
    <div className="card">
      <h3>Submitter tips</h3>
      <p className="muted" style={{ fontSize: 12 }}>
        Escrow vault shares to pay whoever submits your signed intents (each tip is signed with the intent). Escrow: {fmt((escrow.data as bigint | undefined) ?? 0n, 18, 4)} shares.
      </p>
      <input placeholder="shares" value={amt} onChange={(e) => setAmt(e.target.value)} />
      <div className="row" style={{ marginTop: 8 }}>
        <button className="btn" disabled={!isCurator || busy || !amt} onClick={() => run('Fund tips', { address: v.address, abi: QorvexVaultAbi, functionName: 'fundTips', args: [parseUnits(amt, 18)] })}>Fund</button>
        <button className="btn" disabled={!isCurator || busy || !amt} onClick={() => run('Withdraw tips', { address: v.address, abi: QorvexVaultAbi, functionName: 'withdrawTips', args: [parseUnits(amt, 18)] })}>Withdraw</button>
      </div>
    </div>
  );
}

function ClassSetup({ v, isCurator }: { v: any; isCurator: boolean }) {
  const d = useDeployment();
  const { run, busy } = useTx();
  const client = usePublicClient();
  const { data: cls } = useQuery({ queryKey: ['classes', v.address], queryFn: () => api<any>(`/vaults/${v.address}/classes`), refetchInterval: 6000 });
  const [junior, setJunior] = useState(3000);
  const [cover, setCover] = useState(500);
  const [margin, setMargin] = useState(2000);
  const [itm, setItm] = useState(600);
  if (!d.classFactory) return null;
  const attach = async (label: string, functionName: string, args: unknown[], classes: number[]) => {
    const r = await run(label, { address: d.classFactory!, abi: ShareClassFactoryAbi, functionName, args });
    const ev = r.logs.find((l) => l.address.toLowerCase() === d.classFactory!.toLowerCase());
    const module = ev ? (`0x${ev.data.slice(26, 66)}` as Address) : undefined;
    if (!module) return;
    for (const c of classes) await run(`Attach class ${c}`, { address: d.registry, abi: QorvexRegistryAbi, functionName: 'setClassModule', args: [v.address, c, module] });
    await client?.getBlockNumber();
  };
  return (
    <div className="card">
      <h3>Share classes</h3>
      <p className="muted" style={{ fontSize: 12 }}>Attach audited class modules (deployed and allowlisted by the protocol factory).</p>
      {cls?.tranches ? (
        <Check pass rule="Tranches" detail={`junior share ${Number(cls.tranches.juniorAlphaShareBps) / 100}% · cover ${Number(cls.tranches.maxCoverBps) / 100}%`} />
      ) : (
        <div className="row">
          <input type="number" style={{ maxWidth: 90 }} value={junior} onChange={(e) => setJunior(Number(e.target.value))} />
          <span className="muted">junior alpha bps</span>
          <input type="number" style={{ maxWidth: 90 }} value={cover} onChange={(e) => setCover(Number(e.target.value))} />
          <span className="muted">max cover bps</span>
          <button className="btn sm" disabled={!isCurator || busy} onClick={() => attach('Create tranches', 'createTrancheManager', [v.address, junior, cover], [1, 2, 3])}>
            Add senior/junior/verified
          </button>
        </div>
      )}
      {cls?.hedge ? (
        <Check pass rule="Hedged class" detail={cls.hedge.active ? 'hedge open on Panoptic' : 'awaiting first rehedge'} />
      ) : (
        <div className="row" style={{ marginTop: 6 }}>
          <input type="number" style={{ maxWidth: 90 }} value={margin} onChange={(e) => setMargin(Number(e.target.value))} />
          <span className="muted">margin bps</span>
          <input type="number" style={{ maxWidth: 90 }} value={itm} onChange={(e) => setItm(Number(e.target.value))} />
          <span className="muted">ITM ticks</span>
          <button className="btn sm" disabled={!isCurator || busy || !d.panopticPool} onClick={() => attach('Create hedged class', 'createHedgeModule', [v.address, margin, 500, itm], [4])}>
            Add hedged (Panoptic)
          </button>
        </div>
      )}
    </div>
  );
}

export function Curator() {
  const { address } = useAccount();
  const { data: vaults } = useVaults();
  const [params] = useSearchParams();
  const mine = (vaults ?? []).filter((v) => address && (v.curator.toLowerCase() === address.toLowerCase() || v.curatorKey.toLowerCase() === address.toLowerCase()));
  const [tab, setTab] = useState<'desk' | 'launch' | 'ledger' | 'settings' | 'zodiac' | 'record'>((params.get('tab') as any) ?? 'desk');
  const [sel, setSel] = useState<string>('');
  const list = mine.length ? mine : vaults ?? [];
  const filtered = params.get('c') ? list.filter((v) => v.curator.toLowerCase() === params.get('c')!.toLowerCase()) : list;
  const vault = sel || filtered[0]?.address || '';
  return (
    <>
      <div className="spread">
        <div>
          <h1>Curator console</h1>
          <p className="sub">Publish a mandate, run your strategy through signed intents, and build a portable track record.</p>
        </div>
        {tab !== 'launch' && (
          <select style={{ maxWidth: 320 }} value={vault} onChange={(e) => setSel(e.target.value)}>
            {filtered.map((v) => <option key={v.address} value={v.address}>{v.name} · {short(v.address)}</option>)}
          </select>
        )}
      </div>
      <div className="tabs" style={{ marginTop: 16 }}>
        <button className={tab === 'desk' ? 'on' : ''} onClick={() => setTab('desk')}>Strategy desk</button>
        <button className={tab === 'ledger' ? 'on' : ''} onClick={() => setTab('ledger')}>Ledger &amp; passport</button>
        <button className={tab === 'settings' ? 'on' : ''} onClick={() => setTab('settings')}>Settings</button>
        <button className={tab === 'zodiac' ? 'on' : ''} onClick={() => setTab('zodiac')}>Safe policy (Zodiac)</button>
        <button className={tab === 'record' ? 'on' : ''} onClick={() => setTab('record')}>Track record (Brevis)</button>
        <button className={tab === 'launch' ? 'on' : ''} onClick={() => setTab('launch')}>Launch a vault</button>
      </div>
      {tab === 'launch' && <Launch />}
      {tab !== 'launch' && !vault && <p className="note">No vaults yet. <Link to="#" onClick={() => setTab('launch')}>Launch one</Link>.</p>}
      {tab === 'desk' && vault && <StrategyDesk vaultAddr={vault} />}
      {tab === 'ledger' && vault && <LedgerPassport vaultAddr={vault} />}
      {tab === 'settings' && vault && <Settings vaultAddr={vault} />}
      {tab === 'zodiac' && vault && <ZodiacDesk vaultAddr={vault} />}
      {tab === 'record' && <TrackRecord />}
    </>
  );
}
