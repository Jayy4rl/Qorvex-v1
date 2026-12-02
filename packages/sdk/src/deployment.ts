import type { Deployment } from './types.js';

/** Parse a deployments/<network>.json file written by the Foundry deploy scripts. */
export function parseDeployment(json: any): Deployment {
  return {
    ...json,
    chainId: Number(json.chainId),
    poolFee: Number(json.poolFee ?? 500),
    tickSpacing: Number(json.tickSpacing ?? 10),
    wethIsToken0: json.wethIsToken0 === true || json.wethIsToken0 === 'true',
    startBlock: json.startBlock !== undefined ? Number(json.startBlock) : undefined,
  } as Deployment;
}
