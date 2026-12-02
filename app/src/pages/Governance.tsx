import { useState } from 'react';
import { useAccount, useReadContract } from 'wagmi';
import type { Address } from 'viem';
import { MandateVotingAbi, PassportAttesterAbi, ProtocolConfigAbi } from '@qorvex/sdk';
import { useDeployment, useVaults } from '../lib/hooks';
import { short } from '../lib/format';
import { useTx } from '../components/ui';
import { VotingPanel } from '../components/VaultExtras';

/** Protocol governance (timelocked owner) and depositor votes across vaults. */
export function Governance() {
  const d = useDeployment();
  const { address } = useAccount();
  const { run, busy } = useTx();
  const { data: vaults } = useVaults();
  const owner = useReadContract({ address: d.config, abi: ProtocolConfigAbi, functionName: 'owner' });
  const bounds = useReadContract({ address: d.config, abi: ProtocolConfigAbi, functionName: 'bounds' });
  const treasury = useReadContract({ address: d.config, abi: ProtocolConfigAbi, functionName: 'treasury' });
  const exitTol = useReadContract({ address: d.config, abi: ProtocolConfigAbi, functionName: 'exitPriceToleranceBps' });
  const classFactory = useReadContract({ address: d.config, abi: ProtocolConfigAbi, functionName: 'classModuleFactory' });
  const fillerOk = useReadContract({ address: d.config, abi: ProtocolConfigAbi, functionName: 'isFiller', args: [d.filler!], query: { enabled: !!d.filler } });
  const threshold = useReadContract({ address: d.mandateVoting, abi: MandateVotingAbi, functionName: 'thresholdBps', query: { enabled: !!d.mandateVoting } });
  const maxImported = useReadContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'maxImportedEpochs' });
  const importer = useReadContract({ address: d.passport, abi: PassportAttesterAbi, functionName: 'importer' });
  const [newThreshold, setNewThreshold] = useState('');
  const [writer, setWriter] = useState('');
  const [filler, setFiller] = useState('');
  const isGov = address?.toLowerCase() === (owner.data as string | undefined)?.toLowerCase();
  const b = bounds.data as any;
  return (
    <>
      <h1>Governance</h1>
      <p className="sub">Protocol bounds and roles (owned by the governance timelock), depositor votes on mandate changes, and the open passport standard.</p>
      <div className="grid g2" style={{ marginTop: 16 }}>
        <div className="card">
          <h2>Protocol</h2>
          <div className="kv">
            <div className="k">Governance</div><div className="v mono">{short(owner.data as string)}</div>
            <div className="k">Treasury</div><div className="v mono">{short(treasury.data as string)}</div>
            <div className="k">Exit price tolerance</div><div className="v">{Number(exitTol.data ?? 0) / 100}%</div>
            {b && (
              <>
                <div className="k">Max performance fee</div><div className="v">{Number(b.maxPerformanceFeeBps) / 100}% (protocol share {Number(b.protocolFeeShareBps) / 100}%)</div>
                <div className="k">Min timelock</div><div className="v">{Number(b.minTimelock) / 3600}h · max freeze {Number(b.maxFreeze) / 86400}d</div>
                <div className="k">Min bond</div><div className="v">{Number(b.minBondBps) / 100}% · min width {String(b.minWidthTicks)} ticks</div>
                <div className="k">TWAP window</div><div className="v">{Number(b.minTwapWindow) / 60}–{Number(b.maxTwapWindow) / 60} min · max price tolerance {Number(b.maxPriceToleranceBps) / 100}%</div>
              </>
            )}
            <div className="k">Share-class factory</div><div className="v mono">{short(classFactory.data as string)}</div>
            <div className="k">UniswapX filler</div><div className="v mono">{short(d.filler)} {fillerOk.data ? '· allowlisted' : ''}</div>
          </div>
          {!isGov && <p className="note" style={{ marginTop: 8 }}>Changes require the governance timelock{d.chainId === 31337 ? ' (locally: the Deployer account)' : ''}.</p>}
          <div className="row" style={{ marginTop: 8 }}>
            <input placeholder="filler address" value={filler} onChange={(e) => setFiller(e.target.value)} />
            <button className="btn sm" disabled={!isGov || busy || !filler} onClick={() => run('Allow filler', { address: d.config, abi: ProtocolConfigAbi, functionName: 'setFiller', args: [filler as Address, true] })}>Allow</button>
            <button className="btn sm" disabled={!isGov || busy || !filler} onClick={() => run('Remove filler', { address: d.config, abi: ProtocolConfigAbi, functionName: 'setFiller', args: [filler as Address, false] })}>Remove</button>
          </div>
        </div>
        <div className="grid" style={{ alignContent: 'start' }}>
          <div className="card">
            <h2>Depositor voting</h2>
            <p className="muted" style={{ marginTop: 0 }}>A queued risk-increasing change is blocked when objections reach {Number(threshold.data ?? 0) / 100}% of depositor-owned supply.</p>
            <div className="row">
              <input type="number" placeholder="threshold bps" value={newThreshold} onChange={(e) => setNewThreshold(e.target.value)} />
              <button className="btn sm" disabled={!isGov || busy || !newThreshold} onClick={() => run('Set threshold', { address: d.mandateVoting!, abi: MandateVotingAbi, functionName: 'setThreshold', args: [Number(newThreshold)] })}>Set</button>
            </div>
          </div>
          <div className="card">
            <h2>Open passport standard</h2>
            <p className="muted" style={{ marginTop: 0 }}>
              Governance-approved writers (other hooks) attest epochs for their own vaults into the same EAS schema; the Brevis importer ({short(importer.data as string)}) may credit up to {String(maxImported.data ?? '…')} proven historical epochs per curator.
            </p>
            <div className="row">
              <input placeholder="writer (hook) address" value={writer} onChange={(e) => setWriter(e.target.value)} />
              <button className="btn sm" disabled={!isGov || busy || !writer} onClick={() => run('Approve writer', { address: d.passport, abi: PassportAttesterAbi, functionName: 'setWriter', args: [writer as Address, true] })}>Approve</button>
              <button className="btn sm" disabled={!isGov || busy || !writer} onClick={() => run('Revoke writer', { address: d.passport, abi: PassportAttesterAbi, functionName: 'setWriter', args: [writer as Address, false] })}>Revoke</button>
            </div>
          </div>
        </div>
      </div>
      <h2 style={{ marginTop: 24 }}>Mandate changes by vault</h2>
      <div className="grid g2">
        {(vaults ?? []).map((v) => (
          <div key={v.address}>
            <div className="muted" style={{ marginBottom: 4 }}>{v.name} · {short(v.address)}</div>
            <VotingPanel v={v} />
          </div>
        ))}
      </div>
    </>
  );
}
