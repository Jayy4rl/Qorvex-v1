import { useState, type ReactNode } from 'react';
import { NavLink } from 'react-router-dom';
import { useAccount, useConnect, useDisconnect, useBlock } from 'wagmi';
import { useDeployment, useHealth } from '../lib/hooks';
import { short, dateTime, setChainNow } from '../lib/format';
import { api } from '../lib/api';
import { useToast } from './ui';
import { useQueryClient } from '@tanstack/react-query';

function Wallet() {
  const { address, isConnected, connector } = useAccount();
  const { connectors, connect } = useConnect();
  const { disconnect } = useDisconnect();
  const [open, setOpen] = useState(false);
  if (isConnected)
    return (
      <div className="row">
        <span className="badge ok">● {connector?.name}</span>
        <span className="mono">{short(address)}</span>
        <button className="btn sm" onClick={() => disconnect()}>Disconnect</button>
      </div>
    );
  return (
    <div style={{ position: 'relative' }}>
      <button className="btn primary" onClick={() => setOpen(!open)}>Connect wallet</button>
      {open && (
        <div className="card" style={{ position: 'absolute', right: 0, top: 44, zIndex: 10, width: 300, display: 'grid', gap: 6 }}>
          {connectors.map((c) => (
            <button key={c.uid} className="btn" style={{ textAlign: 'left' }} onClick={() => (connect({ connector: c }), setOpen(false))}>
              {c.name}
              {c.id.startsWith('dev-') && <span className="muted mono"> {short(c.id.slice(4))}</span>}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

function DevTools() {
  const d = useDeployment();
  const { address } = useAccount();
  const toast = useToast();
  const qc = useQueryClient();
  const { data: block } = useBlock({ watch: true });
  const { data: health } = useHealth();
  const local = d.chainId === 31337;
  if (!local && !health?.demo) return null;
  const advance = async (seconds: number) => {
    await api('/dev/advance', { method: 'POST', body: JSON.stringify({ seconds }) });
    toast(`Advanced chain time by ${seconds / 3600}h (oracle refreshed, keeper ran)`);
    qc.invalidateQueries();
  };
  return (
    <div style={{ marginTop: 'auto', display: 'grid', gap: 6 }}>
      <div className="nav-h">{local ? 'Local chain' : 'Testnet'}</div>
      <div className="muted" style={{ fontSize: 12, padding: '0 8px' }}>{block ? dateTime(block.timestamp) : '…'}</div>
      {local && (
        <div className="row" style={{ padding: '0 8px' }}>
          <button className="btn sm" onClick={() => advance(3600)}>+1h</button>
          <button className="btn sm" onClick={() => advance(86400)}>+1 day</button>
        </div>
      )}
      {address && (
        <button className="btn sm" style={{ margin: '0 8px' }} onClick={async () => (await api('/dev/faucet', { method: 'POST', body: JSON.stringify({ address }) }), toast('Minted 100 test WETH + 300k test USDC'))}>
          Faucet → my wallet
        </button>
      )}
    </div>
  );
}

export function Layout({ children }: { children: ReactNode }) {
  const d = useDeployment();
  const { data: head } = useBlock({ watch: true });
  if (head) setChainNow(Number(head.timestamp));
  return (
    <div className="shell">
      <aside className="side">
        <div className="brand">
          <div className="logo">◔</div> Qorvex
        </div>
        <nav className="nav">
          <div className="nav-h">Depositors</div>
          <NavLink to="/" end>Explore vaults</NavLink>
          <NavLink to="/portfolio">Portfolio</NavLink>
          <NavLink to="/migrate">Migrate a position</NavLink>
          <NavLink to="/swap">Swap (UniswapX)</NavLink>
          <NavLink to="/lend">Borrow against shares</NavLink>
          <div className="nav-h">Curators</div>
          <NavLink to="/curator">Curator console</NavLink>
          <NavLink to="/records">Track records (Brevis)</NavLink>
          <div className="nav-h">Risk &amp; capital</div>
          <NavLink to="/sentinel">Sentinel</NavLink>
          <NavLink to="/allocator">Allocators</NavLink>
          <NavLink to="/governance">Governance</NavLink>
        </nav>
        <DevTools />
        <div className="muted" style={{ fontSize: 11, padding: '12px 8px 0' }}>chain {d.chainId} · hook {short(d.hook)}</div>
      </aside>
      <main className="main">
        <div className="topbar">
          <div />
          <Wallet />
        </div>
        {children}
      </main>
    </div>
  );
}
