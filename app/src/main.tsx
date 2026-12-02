import React, { useEffect, useMemo, useState } from 'react';
import ReactDOM from 'react-dom/client';
import { WagmiProvider } from 'wagmi';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { BrowserRouter, Route, Routes } from 'react-router-dom';
import type { Deployment } from '@qorvex/sdk';
import './styles.css';
import { API_URL, loadDeployment } from './lib/api';
import { DeploymentContext } from './lib/hooks';
import { makeWagmi } from './lib/wagmi';
import { ToastProvider } from './components/ui';
import { Layout } from './components/Layout';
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

function App() {
  const [d, setD] = useState<Deployment | null>(null);
  const [err, setErr] = useState<string | null>(null);
  useEffect(() => {
    loadDeployment().then(setD).catch((e) => setErr(String(e)));
  }, []);
  const wagmi = useMemo(() => (d ? makeWagmi(d.chainId) : null), [d]);
  if (err)
    return (
      <div className="main">
        <h1>Qorvex</h1>
        <p className="warnbox">Cannot reach the Qorvex API at {API_URL} ({err}). Start the services (see README: `npm run dev:services`).</p>
      </div>
    );
  if (!d || !wagmi) return <div className="main muted">Loading deployment…</div>;
  return (
    <WagmiProvider config={wagmi}>
      <QueryClientProvider client={queryClient}>
        <DeploymentContext.Provider value={d}>
          <ToastProvider>
            <BrowserRouter>
              <Layout>
                <Routes>
                  <Route path="/" element={<Explore />} />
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
                </Routes>
              </Layout>
            </BrowserRouter>
          </ToastProvider>
        </DeploymentContext.Provider>
      </QueryClientProvider>
    </WagmiProvider>
  );
}

ReactDOM.createRoot(document.getElementById('root')!).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
);
