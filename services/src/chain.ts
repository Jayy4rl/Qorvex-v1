import { createPublicClient, createWalletClient, defineChain, http, type Hex, type PublicClient, type WalletClient } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { base, baseSepolia, foundry } from 'viem/chains';
import type { ServiceConfig } from './config.js';

export function chainFor(chainId: number, rpcUrl: string) {
  if (chainId === base.id) return base;
  if (chainId === baseSepolia.id) return baseSepolia;
  if (chainId === foundry.id) return { ...foundry, rpcUrls: { default: { http: [rpcUrl] } } };
  return defineChain({ id: chainId, name: `chain-${chainId}`, nativeCurrency: { name: 'ETH', symbol: 'ETH', decimals: 18 }, rpcUrls: { default: { http: [rpcUrl] } } });
}

export function clients(cfg: ServiceConfig) {
  const chain = chainFor(cfg.deployment.chainId, cfg.rpcUrl);
  const publicClient = createPublicClient({ chain, transport: http(cfg.rpcUrl) }) as PublicClient;
  const wallet = (key?: Hex): WalletClient | undefined =>
    key ? createWalletClient({ chain, transport: http(cfg.rpcUrl), account: privateKeyToAccount(key) }) : undefined;
  return { chain, publicClient, wallet };
}
