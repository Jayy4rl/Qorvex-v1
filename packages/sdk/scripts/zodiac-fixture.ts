/**
 * Writes contracts/test/fixtures/zodiac/policy.json: a mandate compiled by `compileMandateToRoles` against the fixed
 * addresses that test/ZodiacRoles.t.sol deploys to, so the Foundry test applies exactly what the SDK emits to the real
 * Roles v2.1 modifier on a real Safe.
 *
 *   npx tsx packages/sdk/scripts/zodiac-fixture.ts
 */
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { compileMandateToRoles, type RolesCompileContext } from '../src/zodiac.js';
import { FIXTURE_ADDRESSES, FIXTURE_MANDATE } from './zodiac-fixture-data.js';

const ctx: RolesCompileContext = {
  chainId: 8453,
  roleName: 'qorvex-curator',
  feeTiers: [500, 3000],
  allowanceStart: 1_760_000_000n,
  ...FIXTURE_ADDRESSES,
};

const policy = compileMandateToRoles(FIXTURE_MANDATE, ctx);
const out = {
  roleKey: policy.roleKey,
  epochKey: policy.allowances[0].key,
  intervalKey: policy.allowances[1].key,
  calls: policy.calls.map((c) => c.data),
};
const path = fileURLToPath(new URL('../../../contracts/test/fixtures/zodiac/policy.json', import.meta.url));
writeFileSync(path, JSON.stringify(out, null, 2) + '\n');
console.log(`wrote ${policy.calls.length} Roles calls to ${path}`);
