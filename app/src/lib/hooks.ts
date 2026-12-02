import { createContext, useContext } from 'react';
import { useQuery } from '@tanstack/react-query';
import type { Deployment } from '@qorvex/sdk';
import { api } from './api';

export const DeploymentContext = createContext<Deployment | null>(null);
export function useDeployment(): Deployment {
  const d = useContext(DeploymentContext);
  if (!d) throw new Error('deployment not loaded');
  return d;
}

export const useVaults = () => useQuery({ queryKey: ['vaults'], queryFn: () => api<any[]>('/vaults'), refetchInterval: 4000 });
export const useVault = (addr?: string) =>
  useQuery({ queryKey: ['vault', addr], queryFn: () => api<any>(`/vaults/${addr}`), enabled: !!addr, refetchInterval: 4000 });
export const useLedger = (addr?: string) =>
  useQuery({ queryKey: ['ledger', addr], queryFn: () => api<any[]>(`/vaults/${addr}/ledger`), enabled: !!addr, refetchInterval: 6000 });
export const useVaultIntents = (addr?: string) =>
  useQuery({ queryKey: ['intents', addr], queryFn: () => api<any>(`/vaults/${addr}/intents`), enabled: !!addr, refetchInterval: 4000 });
export const usePassport = (curator?: string) =>
  useQuery({ queryKey: ['passport', curator], queryFn: () => api<any>(`/curators/${curator}/passport`), enabled: !!curator, refetchInterval: 8000 });
export const useAlerts = (vault?: string) =>
  useQuery({ queryKey: ['alerts', vault], queryFn: () => api<any[]>(`/alerts${vault ? `?vault=${vault}` : ''}`), refetchInterval: 4000 });

/** Service capabilities: `demo` (faucet, Brevis bridge) on local chains and testnets, `local` (time travel) on anvil. */
export const useHealth = () =>
  useQuery({ queryKey: ['health'], queryFn: () => api<{ chainId: number; local: boolean; demo: boolean }>('/health'), staleTime: 60_000 });
