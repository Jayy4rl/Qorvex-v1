import {
  createHmac,
  createHash,
} from 'node:crypto';
import {
  encodeAbiParameters,
  encodePacked,
  keccak256,
  parseAbiParameters,
  toHex,
  type Hex,
  type PublicClient,
  type Address,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';

/**
 * Chainlink Data Streams access (PRD §9: second price source for PriceGuard).
 *
 * - `DataStreamsApiClient` talks to the real Data Streams REST API with HMAC authentication and returns the
 *   `fullReport` blob that PriceGuard.submitReport verifies on-chain through Chainlink's VerifierProxy.
 *   Requires Data Streams credentials (DATA_STREAMS_API_KEY / DATA_STREAMS_API_SECRET).
 * - `LocalDonSigner` produces reports in the identical on-chain format for local chains, signed by a local
 *   oracle set that the local Chainlink Verifier is configured with (contracts/test/utils/DataStreamsSigner.sol).
 */
export interface StreamsReport {
  feedId: Hex;
  observationsTimestamp: number;
  fullReport: Hex;
}

export interface ReportSource {
  latest(feedId: Hex): Promise<StreamsReport>;
}

export class DataStreamsApiClient implements ReportSource {
  constructor(
    private readonly apiKey: string,
    private readonly apiSecret: string,
    private readonly baseUrl = 'https://api.dataengine.chain.link',
  ) {}

  private headers(method: string, pathWithQuery: string, body = '') {
    const ts = Date.now().toString();
    const bodyHash = createHash('sha256').update(body).digest('hex');
    const toSign = `${method} ${pathWithQuery} ${bodyHash} ${this.apiKey} ${ts}`;
    const sig = createHmac('sha256', this.apiSecret).update(toSign).digest('hex');
    return {
      Authorization: this.apiKey,
      'X-Authorization-Timestamp': ts,
      'X-Authorization-Signature-SHA256': sig,
    };
  }

  async latest(feedId: Hex): Promise<StreamsReport> {
    const path = `/api/v1/reports/latest?feedID=${feedId}`;
    const res = await fetch(this.baseUrl + path, { headers: this.headers('GET', path) });
    if (!res.ok) throw new Error(`Data Streams API ${res.status}: ${await res.text()}`);
    const j = (await res.json()) as { report: { feedID: Hex; observationsTimestamp: number; fullReport: Hex } };
    return { feedId: j.report.feedID, observationsTimestamp: j.report.observationsTimestamp, fullReport: j.report.fullReport };
  }
}

const VERIFIER_ABI = [
  {
    type: 'function',
    name: 'latestConfigDigestAndEpoch',
    stateMutability: 'view',
    inputs: [{ name: 'feedId', type: 'bytes32' }],
    outputs: [
      { name: 'scanLogs', type: 'bool' },
      { name: 'configDigest', type: 'bytes32' },
      { name: 'epoch', type: 'uint32' },
    ],
  },
] as const;

/** Local oracle keys configured into the local Chainlink Verifier (f = 1, four signers; two sign). */
export const LOCAL_DON_KEYS: Hex[] = [
  '0x000000000000000000000000000000000000000000000000000000000000d0a1',
  '0x000000000000000000000000000000000000000000000000000000000000d0a2',
  '0x000000000000000000000000000000000000000000000000000000000000d0a3',
  '0x000000000000000000000000000000000000000000000000000000000000d0a4',
];

export function encodeV3ReportData(feedId: Hex, price: bigint, observedAt: number): Hex {
  return encodeAbiParameters(
    parseAbiParameters('bytes32, uint32, uint32, uint192, uint192, uint32, int192, int192, int192'),
    [feedId, observedAt, observedAt, 0n, 0n, observedAt + 86400, price, price, price],
  );
}

export class LocalDonSigner implements ReportSource {
  private round = 1;
  constructor(
    private readonly client: PublicClient,
    private readonly verifier: Address,
    private readonly priceSource: (feedId: Hex) => Promise<bigint>,
    private readonly keys: Hex[] = LOCAL_DON_KEYS,
  ) {}

  async sign(feedId: Hex, price: bigint, observedAt: number): Promise<Hex> {
    const [, digest] = await this.client.readContract({
      address: this.verifier,
      abi: VERIFIER_ABI,
      functionName: 'latestConfigDigestAndEpoch',
      args: [feedId],
    });
    const data = encodeV3ReportData(feedId, price, observedAt);
    const ctx: [Hex, Hex, Hex] = [digest, toHex(this.round++, { size: 32 }), toHex(0, { size: 32 })];
    const h = keccak256(encodePacked(['bytes32', 'bytes32', 'bytes32', 'bytes32'], [keccak256(data), ...ctx]));
    const rs: Hex[] = [];
    const ss: Hex[] = [];
    let rawVs = 0n;
    for (let i = 0; i < 2; i++) {
      const sig = await privateKeyToAccount(this.keys[i]).sign({ hash: h });
      rs.push(`0x${sig.slice(2, 66)}` as Hex);
      ss.push(`0x${sig.slice(66, 130)}` as Hex);
      const v = parseInt(sig.slice(130, 132), 16);
      rawVs |= BigInt(v - 27) << BigInt(248 - 8 * i);
    }
    return encodeAbiParameters(parseAbiParameters('bytes32[3], bytes, bytes32[], bytes32[], bytes32'), [
      ctx,
      data,
      rs,
      ss,
      toHex(rawVs, { size: 32 }),
    ]);
  }

  async latest(feedId: Hex): Promise<StreamsReport> {
    const block = await this.client.getBlock();
    const observedAt = Number(block.timestamp);
    const price = await this.priceSource(feedId);
    return { feedId, observationsTimestamp: observedAt, fullReport: await this.sign(feedId, price, observedAt) };
  }
}
