import { createContext, useCallback, useContext, useState, type ReactNode } from 'react';
import { useConfig } from 'wagmi';
import { getAccount, switchChain, waitForTransactionReceipt, writeContract, simulateContract } from 'wagmi/actions';
import { useQueryClient } from '@tanstack/react-query';
import { BaseError, ContractFunctionRevertedError, type Abi, type Address } from 'viem';

export function Stat({ k, v, s, tone }: { k: ReactNode; v: ReactNode; s?: ReactNode; tone?: 'pos' | 'neg' }) {
  return (
    <div className="card tight stat">
      <div className="k">{k}</div>
      <div className={`v ${tone ?? ''}`}>{v}</div>
      {s !== undefined && <div className="s">{s}</div>}
    </div>
  );
}

export function TierBadge({ tier }: { tier: number }) {
  const names = ['New', 'Proven', 'Established'];
  const cls = ['info', 'ok', 'ok'][tier] ?? 'info';
  return <span className={`badge ${cls}`}>◆ {names[tier] ?? `Tier ${tier}`}</span>;
}

export function Check({ pass, rule, detail }: { pass: boolean; rule: string; detail?: string }) {
  return (
    <div className="check">
      <span className={`dot ${pass ? 'ok' : 'bad'}`} />
      <span style={{ fontWeight: 600 }}>{rule}</span>
      {detail && <span className="muted" style={{ marginLeft: 'auto', textAlign: 'right' }}>{detail}</span>}
    </div>
  );
}

/** Horizontal price bar: the vault's range, spot and TWAP/oracle markers (ticks). */
export function RangeBar({ lower, upper, spot, refTick, oracle, liquidity }: { lower: number; upper: number; spot: number; refTick?: number; oracle?: number; liquidity: bigint }) {
  const span = Math.max(upper - lower, 200);
  const lo = Math.min(lower, spot) - span * 0.6;
  const hi = Math.max(upper, spot) + span * 0.6;
  const x = (t: number) => `${((t - lo) / (hi - lo)) * 100}%`;
  return (
    <div>
      <div className="range">
        {liquidity > 0n && <div className="band" style={{ left: x(lower), width: `calc(${x(upper)} - ${x(lower)})` }} />}
        {oracle !== undefined && <div className="tick" title="Chainlink" style={{ left: x(oracle), background: 'var(--info)' }} />}
        {refTick !== undefined && <div className="tick" title="TWAP" style={{ left: x(refTick), background: 'var(--warn)' }} />}
        <div className="tick" title="spot" style={{ left: x(spot), background: 'var(--ink)', width: 3 }} />
      </div>
      <div className="row muted" style={{ fontSize: 12, marginTop: 6 }}>
        <span><span className="dot" style={{ background: 'var(--ink)' }} /> spot</span>
        <span><span className="dot" style={{ background: 'var(--warn)' }} /> TWAP</span>
        <span><span className="dot" style={{ background: 'var(--info)' }} /> Chainlink</span>
        <span><span className="dot ok" /> vault range {liquidity > 0n ? `[${lower}, ${upper}]` : '(idle)'}</span>
      </div>
    </div>
  );
}

/** Minimal SVG line chart (alpha index over time etc). */
export function Sparkline({ points, height = 120, baseline }: { points: { x: number; y: number }[]; height?: number; baseline?: number }) {
  if (points.length < 2) return <div className="empty">Not enough history yet: the ledger checkpoints once per epoch.</div>;
  const w = 600;
  const xs = points.map((p) => p.x);
  const ys = points.map((p) => p.y).concat(baseline !== undefined ? [baseline] : []);
  const [x0, x1] = [Math.min(...xs), Math.max(...xs)];
  let [y0, y1] = [Math.min(...ys), Math.max(...ys)];
  if (y1 - y0 < 1e-9) (y0 -= 0.001), (y1 += 0.001);
  const px = (x: number) => ((x - x0) / (x1 - x0 || 1)) * w;
  const py = (y: number) => height - 8 - ((y - y0) / (y1 - y0)) * (height - 16);
  const d = points.map((p, i) => `${i ? 'L' : 'M'}${px(p.x).toFixed(1)},${py(p.y).toFixed(1)}`).join(' ');
  return (
    <svg viewBox={`0 0 ${w} ${height}`} width="100%" height={height} preserveAspectRatio="none" role="img" aria-label="history chart">
      {baseline !== undefined && <line x1={0} x2={w} y1={py(baseline)} y2={py(baseline)} stroke="var(--ink-3)" strokeDasharray="4 4" />}
      <path d={d} fill="none" stroke="var(--accent)" strokeWidth={2} vectorEffect="non-scaling-stroke" />
    </svg>
  );
}

// ------------------------------------------------------------------ transactions + toasts

type Toast = { id: number; text: string; err?: boolean };
const ToastCtx = createContext<(t: string, err?: boolean) => void>(() => {});
export const useToast = () => useContext(ToastCtx);

export function ToastProvider({ children }: { children: ReactNode }) {
  const [items, setItems] = useState<Toast[]>([]);
  const push = useCallback((text: string, err?: boolean) => {
    const id = Date.now() + Math.random();
    setItems((x) => [...x, { id, text, err }]);
    setTimeout(() => setItems((x) => x.filter((t) => t.id !== id)), err ? 9000 : 5000);
  }, []);
  return (
    <ToastCtx.Provider value={push}>
      {children}
      <div className="toast">{items.map((t) => <div key={t.id} className={t.err ? 'err' : ''}>{t.text}</div>)}</div>
    </ToastCtx.Provider>
  );
}

export function errorText(e: unknown): string {
  if (e instanceof BaseError) {
    const r = e.walk((x) => x instanceof ContractFunctionRevertedError) as ContractFunctionRevertedError | null;
    if (r?.data?.errorName) return `${r.data.errorName}${r.data.args?.length ? `(${r.data.args.map(String).join(', ')})` : ''}`;
    return e.shortMessage;
  }
  return (e as Error)?.message ?? String(e);
}

/**
 * Make sure the connected wallet is on the app's chain before it signs or sends anything.
 * Without this, a wallet left on another network (e.g. Ethereum mainnet) would be asked to
 * send the transaction there, to addresses that only exist on the deployment chain.
 */
export function useEnsureChain() {
  const config = useConfig();
  return useCallback(async () => {
    const target = config.chains[0];
    const { connector, status } = getAccount(config);
    if (status !== 'connected' || !connector) return;
    if ((await connector.getChainId()) === target.id) return;
    try {
      await switchChain(config, { chainId: target.id });
    } catch (e) {
      throw new Error(`Switch your wallet to ${target.name} to continue (${errorText(e)})`);
    }
  }, [config]);
}

/** Simulate, send and wait; reports progress and decoded revert reasons. */
export function useTx() {
  const config = useConfig();
  const toast = useToast();
  const qc = useQueryClient();
  const ensureChain = useEnsureChain();
  const [busy, setBusy] = useState(false);
  const run = useCallback(
    async (label: string, call: { address: Address; abi: Abi | readonly unknown[]; functionName: string; args?: readonly unknown[] }) => {
      setBusy(true);
      try {
        await ensureChain();
        // Pinning chainId makes wagmi refuse to send if the wallet is on any other network.
        const { request } = await simulateContract(config, { ...call, chainId: config.chains[0].id } as any);
        const hash = await writeContract(config, request as any);
        toast(`${label}: submitted`);
        const r = await waitForTransactionReceipt(config, { hash });
        if (r.status !== 'success') throw new Error('transaction reverted');
        toast(`${label}: confirmed`);
        await qc.invalidateQueries();
        return r;
      } catch (e) {
        toast(`${label} failed: ${errorText(e)}`, true);
        throw e;
      } finally {
        setBusy(false);
      }
    },
    [config, toast, qc, ensureChain],
  );
  return { run, busy };
}
