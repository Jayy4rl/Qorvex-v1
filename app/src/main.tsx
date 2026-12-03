import React, { useEffect, useMemo, useState } from 'react';
import ReactDOM from 'react-dom/client';
import { WagmiProvider } from 'wagmi';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { BrowserRouter, Navigate, Route, Routes } from 'react-router-dom';
import type { Deployment } from '@qorvex/sdk';
import './styles.css';
import { API_URL, loadDeployment } from './lib/api';
import { DeploymentContext } from './lib/hooks';
import { makeWagmi } from './lib/wagmi';
import { ToastProvider } from './components/ui';
import { Layout } from './components/Layout';
import { LogoMark } from './components/Brand';
import { Landing } from './pages/Landing';
import { Docs } from './pages/Docs';
import { Explore } from './pages/Explore';
import { VaultPage } from './pages/Vault';
import { Portfolio } from './pages/Portfolio';
import { Migrate } from './pages/Migrate';
import { Curator } from './pages/Curator';
import { Sentinel } from './pages/Sentinel';
import { Allocator } from './pages/Allocator';
import { Swap } from './pages/Swap';
import { Lend } from './pages/Lend';
import { Governance } from './pages/Governance';
import { BrevisPage } from './pages/Brevis';

const queryClient = new QueryClient({ defaultOptions: { queries: { retry: 1, refetchOnWindowFocus: false } } });

// The deployment is loaded once and kept, so moving between the landing page and the app does not refetch it.
let deploymentCache: Deployment | null = null;

function Boot({ children }: { children: React.ReactNode }) {
  return (
    <div className="boot">
      <div className="card" style={{ display: 'grid', gap: 14 }}>
        <div className="row" style={{ gap: 12 }}>
          <LogoMark /> <span style={{ fontWeight: 600, fontSize: 18 }}>Qorvex</span>
        </div>
        {children}
      </div>
    </div>
  );
}

/** Every app route: needs the deployment from the services API, the wallet and the app layout. */
function AppRoot() {
  const [d, setD] = useState<Deployment | null>(deploymentCache);
  const [err, setErr] = useState<string | null>(null);
  useEffect(() => {
    if (deploymentCache) return;
    loadDeployment()
      .then((x) => ((deploymentCache = x), setD(x)))
      .catch((e) => setErr(String(e)));
  }, []);
  const wagmi = useMemo(() => (d ? makeWagmi(d.chainId) : null), [d]);
  if (err)
    return (
      <Boot>
        <p className="warnbox" style={{ margin: 0 }}>
          Cannot reach the Qorvex API at {API_URL} ({err}). Start the services (see README: `npm run dev:services`).
        </p>
      </Boot>
    );
  if (!d || !wagmi)
    return (
      <Boot>
        <span className="eyebrow">Loading deployment…</span>
      </Boot>
    );
  return (
    <WagmiProvider config={wagmi}>
      <DeploymentContext.Provider value={d}>
        <ToastProvider>
          <Layout>
            <Routes>
              <Route path="/explore" element={<Explore />} />
              <Route path="/vault/:addr" element={<VaultPage />} />
              <Route path="/portfolio" element={<Portfolio />} />
              <Route path="/migrate" element={<Migrate />} />
              <Route path="/curator" element={<Curator />} />
              <Route path="/sentinel" element={<Sentinel />} />
              <Route path="/allocator" element={<Allocator />} />
              <Route path="/swap" element={<Swap />} />
              <Route path="/lend" element={<Lend />} />
              <Route path="/governance" element={<Governance />} />
              <Route path="/records" element={<BrevisPage />} />
              <Route path="*" element={<Explore />} />
            </Routes>
          </Layout>
        </ToastProvider>
      </DeploymentContext.Provider>
    </WagmiProvider>
  );
}

function App() {
  return (
    <QueryClientProvider client={queryClient}>
      <BrowserRouter>
        <Routes>
          <Route path="/" element={<Landing />} />
          <Route path="/docs" element={<Navigate to="/docs/welcome" replace />} />
          <Route path="/docs/:slug" element={<Docs />} />
          <Route path="/*" element={<AppRoot />} />
        </Routes>
      </BrowserRouter>
    </QueryClientProvider>
  );
}

ReactDOM.createRoot(document.getElementById('root')!).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
);
