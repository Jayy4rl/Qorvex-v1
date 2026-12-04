import { useState, type ReactNode } from 'react';
import { Link, NavLink, useLocation } from 'react-router-dom';
import { useAccount, useConfig, useConnect, useDisconnect, useBlock, useSwitchChain } from 'wagmi';
import { useDeployment, useHealth } from '../lib/hooks';
import { short, dateTime, setChainNow } from '../lib/format';
import { api } from '../lib/api';
import { useToast } from './ui';
import { Brand } from './Brand';
import { useQueryClient } from '@tanstack/react-query';

function Wallet() {
  const { address, isConnected, connector, chainId } = useAccount();
  const { connectors, connect } = useConnect();
  const { disconnect } = useDisconnect();
  const target = useConfig().chains[0];
  const { switchChain, isPending: switching } = useSwitchChain();
  const [open, setOpen] = useState(false);
  if (isConnected)
    return (
      <div className="row">
        {chainId !== target.id ? (
          <button className="btn sm primary" disabled={switching} onClick={() => switchChain({ chainId: target.id })}>
            Wrong network: switch to {target.name}
          </button>
        ) : (
          <span className="badge ok"><span className="dot ok" /> {connector?.name}</span>
        )}
        <span className="mono">{short(address)}</span>
        <button className="btn sm" onClick={() => disconnect()}>Disconnect</button>
      </div>
    );
  return (
    <div style={{ position: 'relative' }}>
      <button className="btn primary" onClick={() => setOpen(!open)}>Connect wallet</button>
      {open && (
        <div className="card" style={{ position: 'absolute', right: 0, top: 48, zIndex: 30, width: 300, display: 'grid', gap: 6, padding: 10, background: 'var(--surface-2)' }}>
          {connectors.map((c) => (
            <button key={c.uid} className="btn" style={{ justifyContent: 'flex-start' }} onClick={() => (connect({ connector: c }), setOpen(false))}>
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

function networkName(chainId: number) {
  return chainId === 84532 ? 'Base Sepolia' : chainId === 8453 ? 'Base' : chainId === 31337 ? 'Local chain' : `Chain ${chainId}`;
}

export function Layout({ children }: { children: ReactNode }) {
  const d = useDeployment();
  const { data: head } = useBlock({ watch: true });
  if (head) setChainNow(Number(head.timestamp));
  const { pathname } = useLocation();
  return (
    <div className="shell">
      <aside className="side">
        <Brand />
        <nav className="nav">
          <div className="nav-h">Depositors</div>
          <NavLink to="/explore">Explore vaults</NavLink>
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
          <div className="nav-h">Help</div>
          <NavLink to="/docs">Documentation</NavLink>
        </nav>
        <DevTools />
        <div className="side-foot">chain {d.chainId} · hook {short(d.hook)}</div>
      </aside>
      <main className="main">
        <div className="topbar">
          <div className="row" style={{ gap: 14 }}>
            <span className="netpill">{networkName(d.chainId)}</span>
            <Link to="/" className="home-link">← Qorvex home</Link>
          </div>
          <Wallet />
        </div>
        <div key={pathname} className="page-in">
          {children}
        </div>
      </main>
    </div>
  );
}
