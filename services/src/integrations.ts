import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { encodeAbiParameters, parseEventLogs, type Address, type Hex, type PublicClient, type WalletClient } from 'viem';
import { AttestationIndexerAbi, EASAbi, type Deployment } from '@qorvex/sdk';

const ZERO_UID = '0x0000000000000000000000000000000000000000000000000000000000000000' as Hex;

/**
 * Local Coinbase Verifications flow. On Base, Coinbase's attester issues the "Verified Account" attestation
 * (coinbase.com/onchain-verify) on the EAS predeploy and indexes it in its AttestationIndexer; locally the
 * Coinbase-attester dev account does the same against the same contracts.
 */
export async function coinbaseVerify(
  client: PublicClient,
  attester: WalletClient,
  indexerAdmin: WalletClient,
  d: Deployment,
  account: Address,
): Promise<{ uid: Hex; attestTx: Hex; indexTx: Hex }> {
  if (!d.coinbaseIndexer || !d.coinbaseSchema || !d.opEasPredeploy) throw new Error('Coinbase indexer not deployed');
  const attestTx = await attester.writeContract({
    address: d.opEasPredeploy,
    abi: EASAbi,
    functionName: 'attest',
    args: [
      {
        schema: d.coinbaseSchema,
        data: {
          recipient: account,
          expirationTime: 0n,
          revocable: true,
          refUID: ZERO_UID,
          data: encodeAbiParameters([{ type: 'bool' }], [true]),
          value: 0n,
        },
      },
    ],
    chain: attester.chain,
    account: attester.account!,
  } as any);
  const rcpt = await client.waitForTransactionReceipt({ hash: attestTx });
  const ev = parseEventLogs({ abi: EASAbi, logs: rcpt.logs, eventName: 'Attested' })[0] as any;
  const uid = ev.args.uid as Hex;
  const indexTx = await indexerAdmin.writeContract({
    address: d.coinbaseIndexer,
    abi: AttestationIndexerAbi,
    functionName: 'index',
    args: [uid],
    chain: indexerAdmin.chain,
    account: indexerAdmin.account!,
  } as any);
  await client.waitForTransactionReceipt({ hash: indexTx });
  return { uid, attestTx, indexTx };
}

const BRIDGE = fileURLToPath(new URL('../../circuits/bin/bridge', import.meta.url));
const DEPLOYMENT = fileURLToPath(new URL('../../contracts/deployments/local.json', import.meta.url));

/** Runs the local Brevis bridge (circuits/cmd/bridge): circuit constraint check, then brevisCallback. */
export function runBrevisBridge(args: string[], rpcUrl: string, deploymentPath = DEPLOYMENT): Promise<any> {
  if (!existsSync(BRIDGE)) {
    return Promise.reject(new Error('Brevis bridge not built: cd circuits && go build -o bin/bridge ./cmd/bridge'));
  }
  return new Promise((resolve, reject) => {
    const p = spawn(BRIDGE, [...args, '-rpc', rpcUrl, '-deployment', deploymentPath], { stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    let err = '';
    p.stdout.on('data', (b) => (out += b));
    p.stderr.on('data', (b) => (err += b));
    p.on('close', () => {
      const line = out.trim().split('\n').filter(Boolean).at(-1);
      try {
        const res = JSON.parse(line ?? '');
        res.ok ? resolve(res) : reject(new Error(res.error));
      } catch {
        reject(new Error((err || out || 'bridge failed').split('\n').filter((l) => !l.startsWith('ignoring')).slice(-3).join(' ')));
      }
    });
  });
}
