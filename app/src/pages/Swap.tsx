import { useState } from 'react';
import { useAccount, useReadContract, useSignTypedData, useBlock } from 'wagmi';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { erc20Abi, maxUint256, keccak256, toHex } from 'viem';
import { EXCLUSIVE_DUTCH_ORDER_WITNESS_TYPES, buildExactInOrder, parseUnits, permit2Domain, serializeOrder } from '@qorvex/sdk';
import { useDeployment, useVault, useVaults } from '../lib/hooks';
import { api } from '../lib/api';
import { ago, fmt, pair, short } from '../lib/format';
import { useTx, useToast, errorText, useEnsureChain } from '../components/ui';

/** Swap through UniswapX: the Qorvex filler crosses the order against a vault rebalance or routes it via the Qorvex pool. */
export function Swap() {
  const d = useDeployment();
  const p = pair(d);
  const { address } = useAccount();
  const { run, busy } = useTx();
  const toast = useToast();
  const qc = useQueryClient();
  const { signTypedDataAsync } = useSignTypedData();
  const ensureChain = useEnsureChain();
  const { data: block } = useBlock({ watch: true });
  const { data: vaults } = useVaults();
  const { data: v } = useVault(vaults?.[0]?.address);
  const [zeroForOne, setZfo] = useState(true);
  const [amount, setAmount] = useState('0.5');
  const [slip, setSlip] = useState(50);
  const tokenIn = zeroForOne ? d.token0 : d.token1;
  const tin = zeroForOne ? p.t0 : p.t1;
  const tout = zeroForOne ? p.t1 : p.t0;
  const allowance = useReadContract({ address: tokenIn, abi: erc20Abi, functionName: 'allowance', args: [address!, d.permit2], query: { enabled: !!address, refetchInterval: 5000 } });
  const { data: orders } = useQuery({ queryKey: ['orders', address], queryFn: () => api<any[]>(`/orders${address ? `?swapper=${address}` : ''}`), refetchInterval: 4000 });
  if (!d.uniswapXReactor) return <p className="note">No UniswapX reactor in this deployment.</p>;
  const amountIn = (() => {
    try {
      return parseUnits(amount || '0', tin.decimals);
    } catch {
      return 0n;
    }
  })();
  const s = (v?.consensus?.ok ? v.consensus.refSqrtPriceX96 : v?.sqrtPriceX96) as bigint | undefined;
  const p2 = s ? s * s : 0n;
  const fair = p2 === 0n ? 0n : zeroForOne ? (amountIn * p2) / 2n ** 192n : (amountIn * 2n ** 192n) / p2;
  const minOut = (fair * BigInt(10_000 - slip)) / 10_000n;
  const place = async () => {
    try {
      if (((allowance.data as bigint | undefined) ?? 0n) < amountIn) {
        await run('Approve Permit2', { address: tokenIn, abi: erc20Abi, functionName: 'approve', args: [d.permit2, maxUint256] });
      }
      const now = BigInt(block?.timestamp ?? BigInt(Math.floor(Date.now() / 1000)));
      const order = buildExactInOrder({
        reactor: d.uniswapXReactor!,
        swapper: address!,
        tokenIn,
        tokenOut: zeroForOne ? d.token1 : d.token0,
        amountIn,
        startOut: fair,
        minOut,
        nonce: BigInt(keccak256(toHex(`${address}${Date.now()}${Math.random()}`))) >> 8n,
        now,
        decaySeconds: 300n,
        deadlineSeconds: 1800n,
      });
      const w = {
        info: order.info,
        decayStartTime: order.decayStartTime,
        decayEndTime: order.decayEndTime,
        exclusiveFiller: order.exclusiveFiller,
        exclusivityOverrideBps: order.exclusivityOverrideBps,
        inputToken: order.input.token,
        inputStartAmount: order.input.startAmount,
        inputEndAmount: order.input.endAmount,
        outputs: order.outputs,
      };
      await ensureChain();
      const signature = await signTypedDataAsync({
        domain: permit2Domain(d.chainId, d.permit2),
        types: EXCLUSIVE_DUTCH_ORDER_WITNESS_TYPES,
        primaryType: 'PermitWitnessTransferFrom',
        message: { permitted: { token: tokenIn, amount: amountIn }, spender: d.uniswapXReactor!, nonce: order.info.nonce, deadline: order.info.deadline, witness: w } as any,
      });
      await api('/orders', { method: 'POST', body: JSON.stringify({ order: serializeOrder(order), signature }) });
      toast('Order signed (Permit2 witness) and posted: the filler nets it against a rebalance or routes it through the Qorvex pool');
      qc.invalidateQueries({ queryKey: ['orders'] });
    } catch (e) {
      toast(`Order failed: ${errorText(e)}`, true);
    }
  };
  return (
    <>
      <h1>Swap via UniswapX</h1>
      <p className="sub">Gasless Dutch-auction orders. Qorvex’s filler crosses them against due vault rebalances (vaults save the swap cost, you get at least your price) or fills them through the Qorvex pool, paying its LPs.</p>
      <div className="grid g2" style={{ marginTop: 16 }}>
        <div className="card">
          <h2>New order</h2>
          <div className="row">
            <button className={`btn ${zeroForOne ? 'primary' : ''}`} onClick={() => setZfo(true)}>Sell {p.t0.symbol}</button>
            <button className={`btn ${!zeroForOne ? 'primary' : ''}`} onClick={() => setZfo(false)}>Sell {p.t1.symbol}</button>
          </div>
          <label className="muted" style={{ marginTop: 8, display: 'block' }}>Amount ({tin.symbol})</label>
          <input value={amount} onChange={(e) => setAmount(e.target.value)} />
          <label className="muted" style={{ marginTop: 8, display: 'block' }}>Max decay below the reference price (bps)</label>
          <input type="number" value={slip} onChange={(e) => setSlip(Number(e.target.value))} />
          <div className="kv" style={{ marginTop: 10 }}>
            <div className="k">Starts at</div><div className="v">{fmt(fair, tout.decimals, 4)} {tout.symbol}</div>
            <div className="k">Decays to (min)</div><div className="v">{fmt(minOut, tout.decimals, 4)} {tout.symbol} over 5 min</div>
            <div className="k">Reference</div><div className="v">{v?.consensus?.ok ? 'guarded TWAP (prices agree)' : 'spot'}</div>
          </div>
          <button className="btn primary" style={{ marginTop: 10 }} disabled={!address || busy || amountIn === 0n || fair === 0n} onClick={place}>Sign &amp; post order</button>
        </div>
        <div className="card">
          <h2>{address ? 'Your orders' : 'Recent orders'}</h2>
          {(orders ?? []).slice(0, 15).map((o) => (
            <div key={o.hash} className="check">
              <span className={`dot ${o.status === 'filled' ? 'ok' : o.status === 'open' ? 'warn' : 'bad'}`} />
              <span className="mono">{short(o.hash)}</span>
              <span className="muted">{o.status}{o.reason ? ` · ${o.reason}` : ''}</span>
              <span className="muted" style={{ marginLeft: 'auto' }}>{ago(o.created_at)}</span>
            </div>
          ))}
          {!orders?.length && <div className="muted">No orders yet.</div>}
        </div>
      </div>
    </>
  );
}
