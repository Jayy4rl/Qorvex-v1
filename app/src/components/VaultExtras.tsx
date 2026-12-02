import { useState } from 'react';
import { useAccount, useReadContract, useBlock } from 'wagmi';
import { useQuery } from '@tanstack/react-query';
import { erc20Abi, maxUint256, type Address } from 'viem';
import { ClassTokenAbi, HedgeModuleAbi, MandateVotingAbi, PassportAttesterAbi, QorvexRegistryAbi, QorvexVaultAbi, parseUnits } from '@qorvex/sdk';
import { useDeployment } from '../lib/hooks';
import { api } from '../lib/api';
import { dateTime, fmt, short } from '../lib/format';
import { Check, useTx, useToast, errorText } from './ui';

const KIND = ['mandate', 'curator key', 'curator replacement'];
const STATUS = ['none', 'queued', 'executed', 'vetoed', 'cancelled'];
const CLASS_INFO: Record<number, { name: string; blurb: string }> = {
  1: { name: 'Senior', blurb: 'Keeps most of its alpha; the junior pool covers its shortfall up to the cover cap.' },
  2: { name: 'Junior', blurb: 'Earns a share of senior alpha; absorbs senior losses first.' },
  3: { name: 'Verified senior', blurb: 'Senior terms for Coinbase-verified wallets (the class token only moves between verified wallets).' },
  4: { name: 'Hedged', blurb: 'Vault shares delta-hedged with a Panoptic short in-the-money call.' },
};

function useClasses(vault: string) {
  return useQuery({ queryKey: ['classes', vault], queryFn: () => api<any>(`/vaults/${vault}/classes`), refetchInterval: 6000 });
}

/** Release 3 share classes: deposit into a class, redeem class tokens, see pools and hedge status. */
export function ClassesPanel({ v }: { v: any }) {
  const d = useDeployment();
  const { address } = useAccount();
  const { run, busy } = useTx();
  const toast = useToast();
  const { data: cls } = useClasses(v.address);
  const [klass, setKlass] = useState(1);
  const [a0, setA0] = useState(d.wethIsToken0 ? '1' : '3000');
  const [a1, setA1] = useState(d.wethIsToken0 ? '3000' : '1');
  const [redeem, setRedeem] = useState('');
  const verified = useQuery({
    queryKey: ['verified', address],
    queryFn: () => api<any>(`/verified/${address}`),
    enabled: !!address,
    refetchInterval: 8000,
  });
  if (!cls) return null;
  if (!cls.tranches && !cls.hedge)
    return (
      <div className="card">
        <h2>Share classes</h2>
        <p className="muted">This vault only offers the Standard class. Curators attach senior/junior tranches, the Coinbase-verified senior class or the Panoptic-hedged class from the curator console.</p>
      </div>
    );
  const classes: any[] = [...(cls.tranches?.classes ?? []), ...(cls.hedge ? [{ id: 4, name: 'Hedged', token: cls.hedge.token, supply: cls.hedge.supply }] : [])];
  const cur = classes.find((c) => c.id === klass) ?? classes[0];
  const token = cur?.token as Address | undefined;
  const dec0 = d.wethIsToken0 ? 18 : 6;
  const dec1 = d.wethIsToken0 ? 6 : 18;
  const deposit = async () => {
    const x0 = parseUnits(a0 || '0', dec0);
    const x1 = parseUnits(a1 || '0', dec1);
    for (const [t, amt] of [[d.token0, x0], [d.token1, x1]] as const) {
      if (amt > 0n) await run('Approve', { address: t, abi: erc20Abi, functionName: 'approve', args: [v.address, maxUint256] });
    }
    await run(`Deposit into ${CLASS_INFO[cur.id].name}`, { address: v.address, abi: QorvexVaultAbi, functionName: 'deposit', args: [x0, x1, 0n, cur.id, address] });
  };
  return (
    <div className="card">
      <h2>Share classes</h2>
      <div className="grid g4" style={{ marginBottom: 12 }}>
        {classes.map((c) => (
          <button key={c.id} className={`card tight ${c.id === cur.id ? 'sel' : ''}`} style={{ textAlign: 'left', cursor: 'pointer' }} onClick={() => setKlass(c.id)}>
            <div style={{ fontWeight: 700 }}>{CLASS_INFO[c.id].name}</div>
            <div className="muted" style={{ fontSize: 12 }}>{fmt(c.supply ?? 0n, 18)} class tokens</div>
            {c.pool !== undefined && <div className="muted" style={{ fontSize: 12 }}>{fmt(c.pool, 18)} vault shares</div>}
          </button>
        ))}
      </div>
      <p className="note">{CLASS_INFO[cur.id].blurb}</p>
      {cur.id === 3 && (
        <div className="row" style={{ marginBottom: 8 }}>
          {verified.data?.verified ? (
            <span className="badge ok">✓ Coinbase verified</span>
          ) : (
            <>
              <span className="badge warn">Not verified</span>
              {d.chainId === 31337 ? (
                <button
                  className="btn sm"
                  disabled={!address}
                  onClick={async () => {
                    try {
                      await api('/dev/coinbase-verify', { method: 'POST', body: JSON.stringify({ address }) });
                      toast('Coinbase "Verified Account" attestation issued and indexed');
                      verified.refetch();
                    } catch (e) {
                      toast(errorText(e), true);
                    }
                  }}
                >
                  Verify (local Coinbase attester)
                </button>
              ) : (
                <a className="btn sm" href="https://www.coinbase.com/onchain-verify" target="_blank" rel="noreferrer">Get verified on Coinbase</a>
              )}
            </>
          )}
        </div>
      )}
      {cur.id === 4 && cls.hedge && (
        <div className="kv" style={{ marginBottom: 8 }}>
          <div className="k">Hedge</div>
          <div className="v">{cls.hedge.active ? `short ITM call, size ${fmt(cls.hedge.size, 18, 4)}, strike tick ${cls.hedge.strike}` : 'unhedged (opens at the next rehedge)'}</div>
          <div className="k">Net token0 delta</div>
          <div className="v">{fmt(BigInt(cls.hedge.netDelta0 ?? 0), 18, 4)}</div>
          <div className="k">Panoptic margin</div>
          <div className="v">{fmt(cls.hedge.marginAssets, dec1, 2)} (token1 value)</div>
          <div className="k">Class value</div>
          <div className="v">{fmt(cls.hedge.classValue, dec1, 2)}</div>
        </div>
      )}
      <div className="grid g2">
        <div>
          <label className="muted">token0</label>
          <input value={a0} onChange={(e) => setA0(e.target.value)} />
        </div>
        <div>
          <label className="muted">token1</label>
          <input value={a1} onChange={(e) => setA1(e.target.value)} />
        </div>
      </div>
      <div className="row" style={{ marginTop: 8 }}>
        <button className="btn primary" disabled={!address || busy || (cur.id === 3 && !verified.data?.verified)} onClick={deposit}>
          Deposit into {CLASS_INFO[cur.id].name}
        </button>
      </div>
      {token && <ClassBalance token={token} klass={cur.id} vault={v.address} redeem={redeem} setRedeem={setRedeem} />}
      {cur.id === 4 && cls.hedge && <MarginClaim hedge={cls.hedge.address} />}
    </div>
  );
}

function ClassBalance({ token, klass, vault, redeem, setRedeem }: { token: Address; klass: number; vault: string; redeem: string; setRedeem: (s: string) => void }) {
  const { address } = useAccount();
  const { run, busy } = useTx();
  const bal = useReadContract({ address: token, abi: ClassTokenAbi, functionName: 'balanceOf', args: [address!], query: { enabled: !!address, refetchInterval: 5000 } });
  const b = (bal.data as bigint | undefined) ?? 0n;
  return (
    <div className="row" style={{ marginTop: 12 }}>
      <span className="muted">Your class tokens: {fmt(b, 18, 4)}</span>
      <input style={{ maxWidth: 140 }} placeholder="amount" value={redeem} onChange={(e) => setRedeem(e.target.value)} />
      <button className="btn sm" onClick={() => setRedeem(fmt(b, 18, 18).replace(/,/g, ''))}>max</button>
      <button
        className="btn"
        disabled={!address || busy || b === 0n}
        onClick={() => run('Redeem class tokens', { address: vault as Address, abi: QorvexVaultAbi, functionName: 'requestWithdraw', args: [parseUnits(redeem || '0', 18), klass] })}
      >
        Redeem (exit queue rules apply)
      </button>
    </div>
  );
}

function MarginClaim({ hedge }: { hedge: Address }) {
  const { address } = useAccount();
  const { run, busy } = useTx();
  const c0 = useReadContract({ address: hedge, abi: HedgeModuleAbi, functionName: 'marginClaim0', args: [address!], query: { enabled: !!address } });
  const c1 = useReadContract({ address: hedge, abi: HedgeModuleAbi, functionName: 'marginClaim1', args: [address!], query: { enabled: !!address } });
  const has = ((c0.data as bigint | undefined) ?? 0n) + ((c1.data as bigint | undefined) ?? 0n) > 0n;
  if (!has) return null;
  return (
    <div className="row" style={{ marginTop: 8 }}>
      <span className="badge warn">Margin claim pending (the hedge was open when you exited)</span>
      <button className="btn sm" disabled={busy} onClick={() => run('Claim Panoptic margin', { address: hedge, abi: HedgeModuleAbi, functionName: 'claimMargin', args: [address] })}>
        Claim margin
      </button>
    </div>
  );
}

/** Queued mandate changes with depositor voting (lock shares to object). */
export function VotingPanel({ v }: { v: any }) {
  const d = useDeployment();
  const { address } = useAccount();
  const { run, busy } = useTx();
  const { data: block } = useBlock({ watch: true });
  const { data: changes } = useQuery({ queryKey: ['changes', v.address], queryFn: () => api<any[]>(`/vaults/${v.address}/changes`), refetchInterval: 5000 });
  const threshold = useReadContract({ address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'thresholdBps', query: { enabled: !!d.mandateVoting } });
  const [amt, setAmt] = useState<Record<string, string>>({});
  const now = Number(block?.timestamp ?? 0n);
  const list = (changes ?? []).filter((c) => c.status === 1);
  if (!d.mandateVoting) return null;
  return (
    <div className="card">
      <h2>Mandate changes &amp; depositor vote</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Risk-increasing changes wait out the timelock. Lock shares to object: at {Number(threshold.data ?? 2000) / 100}% of depositor-owned supply the change is
        blocked. Locked shares keep their exposure and unlock instantly.
      </p>
      {list.map((c) => (
        <ChangeRow key={String(c.id)} c={c} v={v} now={now} amt={amt[String(c.id)] ?? ''} setAmt={(s: string) => setAmt({ ...amt, [String(c.id)]: s })} busy={busy} run={run} address={address} />
      ))}
      {!list.length && <div className="muted">No pending changes.</div>}
      {(changes ?? []).filter((c) => c.status !== 1).slice(0, 5).map((c) => (
        <div key={String(c.id)} className="check">
          <span className={`dot ${c.status === 2 ? 'ok' : 'bad'}`} />
          <span>#{String(c.id)} {KIND[c.kind]}</span>
          <span className="muted">{c.blocked ? 'blocked by depositors' : STATUS[c.status]}</span>
        </div>
      ))}
    </div>
  );
}

function ChangeRow({ c, v, now, amt, setAmt, busy, run, address }: any) {
  const d = useDeployment();
  const locked = useReadContract({ address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'lockedBy', args: [BigInt(c.id), address!], query: { enabled: !!address, refetchInterval: 5000 } });
  const votable = c.kind !== 1 && now < c.eta;
  const mine = (locked.data as bigint | undefined) ?? 0n;
  const isCurator = address?.toLowerCase() === v.curator?.toLowerCase();
  return (
    <div className="card tight" style={{ marginBottom: 8 }}>
      <div className="spread">
        <div>
          <b>#{String(c.id)} {KIND[c.kind]}</b> <span className="muted">· executable {dateTime(c.eta)} · proposer {short(c.proposer)}</span>
        </div>
        <span className={`badge ${c.blocked ? 'bad' : 'warn'}`}>{c.objectionBps !== null ? `${(Number(c.objectionBps) / 100).toFixed(2)}% object` : ''}</span>
      </div>
      <div className="row" style={{ marginTop: 8 }}>
        {votable && !isCurator && (
          <>
            <input style={{ maxWidth: 140 }} placeholder="shares" value={amt} onChange={(e) => setAmt(e.target.value)} />
            <button
              className="btn sm danger"
              disabled={!address || busy || !amt}
              onClick={async () => {
                const shares = parseUnits(amt, 18);
                await run('Approve shares', { address: v.address, abi: QorvexVaultAbi, functionName: 'approve', args: [d.mandateVoting, shares] });
                await run(`Object to #${c.id}`, { address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'object', args: [BigInt(c.id), shares] });
              }}
            >
              Lock &amp; object
            </button>
          </>
        )}
        {mine > 0n && (
          <button className="btn sm" disabled={busy} onClick={() => run('Unlock shares', { address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'unlock', args: [BigInt(c.id), mine] })}>
            Unlock my {fmt(mine, 18, 4)} shares
          </button>
        )}
        {isCurator && (
          <button className="btn sm" disabled={busy} onClick={() => run(`Cancel #${c.id}`, { address: d.registry, abi: QorvexRegistryAbi, functionName: 'cancelChange', args: [BigInt(c.id)] })}>
            Cancel (proposer)
          </button>
        )}
        {now >= c.eta && (
          <button className="btn sm primary" disabled={busy} onClick={() => run(`Execute #${c.id}`, { address: d.registry, abi: QorvexRegistryAbi, functionName: 'executeMandate', args: [BigInt(c.id)] })}>
            Execute (anyone)
          </button>
        )}
        {!votable && c.kind === 1 && <span className="muted">Curator-key changes are not votable.</span>}
      </div>
    </div>
  );
}

/** Permissionless upkeep: checkpoint, dead-man widen, passport backfill. */
export function MaintenancePanel({ v, ledger }: { v: any; ledger?: any[] }) {
  const d = useDeployment();
  const { run, busy } = useTx();
  const { data: block } = useBlock({ watch: true });
  const now = Number(block?.timestamp ?? 0n);
  const epochEnd = Number(v.epochStart) + Number(v.mandate.epochLength);
  const absent = Number(v.epoch) >= Number(v.lastCuratorEpoch) + Number(v.mandate.deadmanEpochs);
  const missing = (ledger ?? []).filter((l) => l.attestation === '0x0000000000000000000000000000000000000000000000000000000000000000');
  return (
    <div className="card">
      <h2>Upkeep (anyone)</h2>
      <p className="muted" style={{ marginTop: 0 }}>Keepers and Reactive Network normally do these; every one is public so the vault never depends on them.</p>
      <Check pass={now < epochEnd} rule="Epoch checkpoint" detail={now >= epochEnd ? 'due now' : `next ${dateTime(epochEnd)}`} />
      <Check pass={!absent} rule="Curator activity (dead-man switch)" detail={absent ? `absent ${v.mandate.deadmanEpochs}+ epochs: anyone may widen` : 'active'} />
      <Check pass={missing.length === 0} rule="Passport attestations" detail={missing.length ? `${missing.length} epoch(s) deferred (EAS was unavailable)` : 'complete'} />
      <div className="row" style={{ marginTop: 10 }}>
        <button className="btn" disabled={busy || now < epochEnd} onClick={() => run('Checkpoint', { address: v.address, abi: QorvexVaultAbi, functionName: 'checkpoint', args: [] })}>
          Checkpoint epoch
        </button>
        <button className="btn" disabled={busy || !absent} onClick={() => run('Widen to safe range', { address: v.address, abi: QorvexVaultAbi, functionName: 'widenToSafeRange', args: [] })}>
          Widen to safe range
        </button>
        {missing.slice(0, 3).map((l) => (
          <button key={l.epoch} className="btn" disabled={busy} onClick={() => run(`Backfill epoch ${l.epoch}`, { address: d.passport, abi: PassportAttesterAbi, functionName: 'backfill', args: [v.address, BigInt(l.epoch)] })}>
            Backfill epoch {l.epoch}
          </button>
        ))}
      </div>
    </div>
  );
}
