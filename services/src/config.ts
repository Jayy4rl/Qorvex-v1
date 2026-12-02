import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { parseDeployment, type Deployment } from '@qorvex/sdk';
import type { Hex } from 'viem';

export interface ServiceConfig {
  rpcUrl: string;
  port: number;
  dbPath: string;
  deployment: Deployment;
  keeperKey?: Hex; // submits checkpoints, due intents and queue processing; holds no user funds
  priceMode: 'local' | 'chainlink' | 'off';
  dataStreamsKey?: string;
  dataStreamsSecret?: string;
  dataStreamsUrl?: string;
  alertWebhook?: string;
  pollMs: number;
  local: boolean; // anvil: chain time travel, local Coinbase attester
  demo: boolean; // market simulator, demo curator bot, test-token faucet, Brevis bridge (local chains and testnets)
  deploymentPath: string;
  oracleKeys?: Hex[]; // operator-held oracle set for PRICE_MODE=local on testnets (ORACLE_SIGNER_KEYS)
  curatorBotKey?: Hex;
  marketSimKey?: Hex;
}

const env = (k: string) => process.env[k];

export function loadConfig(): ServiceConfig {
  const deploymentPath = resolve(env('DEPLOYMENT') ?? '../contracts/deployments/local.json');
  const deployment = parseDeployment(JSON.parse(readFileSync(deploymentPath, 'utf8')));
  const local = (env('LOCAL') ?? (deployment.chainId === 31337 ? '1' : '0')) === '1';
  const demo = (env('DEMO') ?? (local ? '1' : '0')) === '1';
  const oracleKeys = env('ORACLE_SIGNER_KEYS')?.split(',').map((k) => k.trim() as Hex).filter(Boolean);
  return {
    rpcUrl: env('RPC_URL') ?? 'http://127.0.0.1:8545',
    port: Number(env('PORT') ?? 8787),
    dbPath: env('DB_PATH') ?? resolve('qorvex.db'),
    deployment,
    keeperKey: env('KEEPER_PRIVATE_KEY') as Hex | undefined,
    priceMode: (env('PRICE_MODE') as ServiceConfig['priceMode']) ?? (local || deployment.oracleMode === 'self' ? 'local' : 'chainlink'),
    dataStreamsKey: env('DATA_STREAMS_API_KEY'),
    dataStreamsSecret: env('DATA_STREAMS_API_SECRET'),
    dataStreamsUrl: env('DATA_STREAMS_URL'),
    alertWebhook: env('ALERT_WEBHOOK_URL'),
    pollMs: Number(env('POLL_MS') ?? 2000),
    local,
    demo,
    deploymentPath,
    oracleKeys,
    curatorBotKey: env('CURATOR_BOT_KEY') as Hex | undefined,
    marketSimKey: env('MARKET_SIM_KEY') as Hex | undefined,
  };
}
