import { useState } from 'react';
import { useAccount, useReadContract } from 'wagmi';
import { encodeAbiParameters, erc20Abi, keccak256, parseAbiParameters, type Address } from 'viem';
import { CollateralOracleAbi, MorphoBlueAbi, QorvexVaultAbi, parseUnits } from '@qorvex/sdk';
import { useDeployment } from '../lib/hooks';
import { fmt, short } from '../lib/format';
import { Stat, useTx } from '../components/ui';

const LLTV = 770000000000000000n;

/** Qorvex shares as Morpho Blue collateral (release 4), priced by the CollateralOracle. */
export function Lend() {
  const d = useDeployment();
  const { address } = useAccount();
  const { run, busy } = useTx();
  const [col, setCol] = useState('');
  const [debt, setDebt] = useState('');
  if (!d.morphoBlue || !d.collateralOracle || !d.demoVault) return <p className="note">No Morpho Blue market in this deployment.</p>;
  const mp = { loanToken: d.usdc, collateralToken: d.demoVault, oracle: d.collateralOracle, irm: '0x0000000000000000000000000000000000000000' as Address, lltv: LLTV };
  const id = keccak256(encodeAbiParameters(parseAbiParameters('address, address, address, address, uint256'), [mp.loanToken, mp.collateralToken, mp.oracle, mp.irm, mp.lltv]));
  return <LendInner d={d} mp={mp} id={id} address={address} run={run} busy={busy} col={col} setCol={setCol} debt={debt} setDebt={setDebt} />;
}

function LendInner({ d, mp, id, address, run, busy, col, setCol, debt, setDebt }: any) {
  const refetch = { refetchInterval: 5000 };
  const value = useReadContract({ address: d.collateralOracle, abi: CollateralOracleAbi, functionName: 'shareValue', query: refetch });
  const haircut = useReadContract({ address: d.collateralOracle, abi: CollateralOracleAbi, functionName: 'haircutBps' });
  const market = useReadContract({ address: d.morphoBlue, abi: MorphoBlueAbi, functionName: 'market', args: [id], query: refetch });
  const pos = useReadContract({ address: d.morphoBlue, abi: MorphoBlueAbi, functionName: 'position', args: [id, address!], query: { ...refetch, enabled: !!address } });
  const shares = useReadContract({ address: d.demoVault, abi: QorvexVaultAbi, functionName: 'balanceOf', args: [address!], query: { ...refetch, enabled: !!address } });
  const [sv, ok] = ((value.data as any) ?? [0n, false]) as [bigint, boolean];
  const m = (market.data as any) ?? [0n, 0n, 0n, 0n, 0n, 0n];
  const [, borrowShares, collateral] = ((pos.data as any) ?? [0n, 0n, 0n]) as [bigint, bigint, bigint];
  const borrowed = m[3] > 0n ? (borrowShares * m[2] + m[3] - 1n) / m[3] : 0n;
  const colValue = (collateral * sv) / 10n ** 18n;
  const maxBorrow = (colValue * LLTV) / 10n ** 18n;
  const health = borrowed > 0n ? Number((maxBorrow * 10_000n) / borrowed) / 10_000 : Infinity;
  const call = (label: string, functionName: string, args: unknown[]) => run(label, { address: d.morphoBlue, abi: MorphoBlueAbi, functionName, args });
  return (
    <>
      <h1>Borrow against vault shares</h1>
      <p className="sub">Morpho Blue market: USDC loans against Qorvex shares ({short(d.demoVault)}), LLTV 77%. The CollateralOracle values a share at the guarded reference price (spot, TWAP and Chainlink must agree) minus a {Number(haircut.data ?? 0) / 100}% haircut, and never at a manipulable spot price.</p>
      <div className="grid g4" style={{ margin: '16px 0' }}>
        <Stat k="Share value (oracle)" v={`${fmt(sv, 6, 4)} USDC`} s={ok ? 'prices agree' : 'fallback: spot/TWAP, doubled haircut'} />
        <Stat k="Market supply" v={`${fmt(m[0], 6, 0)} USDC`} s={`${fmt(m[2], 6, 0)} borrowed`} />
        <Stat k="Your collateral" v={`${fmt(collateral, 18, 4)} shares`} s={`${fmt(colValue, 6, 2)} USDC`} />
        <Stat k="Your debt" v={`${fmt(borrowed, 6, 2)} USDC`} s={borrowed > 0n ? `health ${health.toFixed(2)}` : 'no debt'} tone={health < 1.1 ? 'neg' : undefined} />
      </div>
      <div className="grid g2">
        <div className="card">
          <h2>Collateral</h2>
          <p className="muted">Wallet: {fmt((shares.data as bigint | undefined) ?? 0n, 18, 4)} shares</p>
          <input placeholder="shares" value={col} onChange={(e) => setCol(e.target.value)} />
          <div className="row" style={{ marginTop: 8 }}>
            <button
              className="btn primary"
              disabled={!address || busy || !col}
              onClick={async () => {
                const a = parseUnits(col, 18);
                await run('Approve shares', { address: d.demoVault, abi: QorvexVaultAbi, functionName: 'approve', args: [d.morphoBlue, a] });
                await call('Supply collateral', 'supplyCollateral', [mp, a, address, '0x']);
              }}
            >
              Supply
            </button>
            <button className="btn" disabled={!address || busy || !col} onClick={() => call('Withdraw collateral', 'withdrawCollateral', [mp, parseUnits(col, 18), address, address])}>Withdraw</button>
          </div>
        </div>
        <div className="card">
          <h2>Loan</h2>
          <p className="muted">Borrowable: {fmt(maxBorrow > borrowed ? maxBorrow - borrowed : 0n, 6, 2)} USDC</p>
          <input placeholder="USDC" value={debt} onChange={(e) => setDebt(e.target.value)} />
          <div className="row" style={{ marginTop: 8 }}>
            <button className="btn primary" disabled={!address || busy || !debt} onClick={() => call('Borrow', 'borrow', [mp, parseUnits(debt, 6), 0n, address, address])}>Borrow</button>
            <button
              className="btn"
              disabled={!address || busy || borrowShares === 0n}
              onClick={async () => {
                await run('Approve USDC', { address: d.usdc, abi: erc20Abi, functionName: 'approve', args: [d.morphoBlue, borrowed + borrowed / 100n + 1n] }); // debt plus 1% for interest accrued before the repay lands
                await call('Repay all', 'repay', [mp, 0n, borrowShares, address, '0x']);
              }}
            >
              Repay all
            </button>
          </div>
        </div>
      </div>
    </>
  );
}
