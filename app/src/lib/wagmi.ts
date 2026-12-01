import { createConfig, http } from 'wagmi';
import { injected, mock } from 'wagmi/connectors';
import { defineChain, type Address } from 'viem';
import { base, baseSepolia } from 'viem/chains';
import { RPC_URL } from './api';

/** Local anvil accounts (unlocked on anvil, so the mock connector can sign through the node). */
export const DEV_ACCOUNTS: { label: string; address: Address }[] = [
  { label: 'Depositor (Alice)', address: '0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65' },
  { label: 'Curator (operator)', address: '0x70997970C51812dc3A010C7d01b50e0d17dc79C8' },
  { label: 'Curator signing key', address: '0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC' },
  { label: 'Sentinel (risk owner)', address: '0x90F79bf6EB2c4f870365E785982E1f101E93b906' },
  { label: 'Allocator (Morpho)', address: '0x9965507D1a55bcC2695C58ba16FB37d819B0A4dc' },
  { label: 'Deployer / governance', address: '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266' },
];

export function makeWagmi(chainId: number) {
  const chain =
    chainId === base.id
      ? base
      : chainId === baseSepolia.id
        ? baseSepolia
        : defineChain({ id: chainId, name: chainId === 31337 ? 'Anvil (local)' : `Chain ${chainId}`, nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 }, rpcUrls: { default: { http: [RPC_URL] } } });
  const connectors = [injected()];
  if (chainId === 31337) {
    for (const a of DEV_ACCOUNTS) {
      const base = mock({ accounts: [a.address], features: { reconnect: true } });
      connectors.push(((cfg: any) => ({ ...base(cfg), id: `dev-${a.address}`, name: `${a.label}` })) as any);
    }
  }
  return createConfig({ chains: [chain], connectors, transports: { [chain.id]: http(RPC_URL) } as any });
}
