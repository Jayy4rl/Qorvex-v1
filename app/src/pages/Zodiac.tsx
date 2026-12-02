import { useMemo, useState } from 'react';
import { useAccount, useReadContract } from 'wagmi';
import { erc20Abi, type Address } from 'viem';
import { GnosisSafeAbi, compileMandateToRoles, rolesAbi, toSafeTransactionBuilder, type Mandate } from '@qorvex/sdk';
import { useDeployment, useVault } from '../lib/hooks';
import { fmt, short } from '../lib/format';
import { Check, useTx, useToast, errorText } from '../components/ui';

const ENFORCEMENT: Record<string, string> = {
  'roles-operator': 'Roles operator',
  'custom-condition': 'MandateRolesCondition',
  'roles-allowance': 'Roles allowance',
  'not-applicable': 'vault-only rule',
};

/** Mandate → Zodiac Roles: the same rulebook bounds the curator's Safe-held Uniswap v3 positions (PRD §4). */
export function ZodiacDesk({ vaultAddr }: { vaultAddr: string }) {
  const d = useDeployment();
  const { address } = useAccount();
  const { data: v } = useVault(vaultAddr);
  const { run, busy } = useTx();
  const toast = useToast();
  const [fees, setFees] = useState('500,3000');
  const ready = !!(d.curatorSafe && d.zodiacRoles && d.mandateRolesCondition && d.v3PositionManager && d.v3SwapRouter);
  const owners = useReadContract({ address: d.curatorSafe, abi: GnosisSafeAbi, functionName: 'getOwners', query: { enabled: !!d.curatorSafe } });
  const enabled = useReadContract({ address: d.curatorSafe, abi: GnosisSafeAbi, functionName: 'isModuleEnabled', args: [d.zodiacRoles!], query: { enabled: ready } });
  const safeBal0 = useReadContract({ address: d.token0, abi: erc20Abi, functionName: 'balanceOf', args: [d.curatorSafe!], query: { enabled: ready } });
  const safeBal1 = useReadContract({ address: d.token1, abi: erc20Abi, functionName: 'balanceOf', args: [d.curatorSafe!], query: { enabled: ready } });
  const roleName = `qorvex-${vaultAddr.slice(2, 10).toLowerCase()}`;
  const policy = useMemo(() => {
    if (!v || !ready) return null;
    try {
      const m: Mandate = { ...v.mandate, maxTvl: BigInt(v.mandate.maxTvl) };
      return compileMandateToRoles(m, {
        chainId: d.chainId,
        avatar: d.curatorSafe!,
        roles: d.zodiacRoles!,
        roleName,
        member: v.curator,
        token0: d.token0,
        token1: d.token1,
        feeTiers: fees.split(',').map((x) => Number(x.trim())).filter(Boolean),
        positionManager: d.v3PositionManager!,
        swapRouter: d.v3SwapRouter!,
        condition: d.mandateRolesCondition!,
      });
    } catch (e) {
      return { error: errorText(e) } as any;
    }
  }, [v, ready, fees, d, roleName]);
  if (!v) return <div className="muted">Loading…</div>;
  if (!ready) return <p className="note">This deployment has no curator Safe / Roles modifier configured. The compiler is in the SDK: <code>compileMandateToRoles(mandate, ctx)</code>.</p>;
  const isOwner = ((owners.data as Address[] | undefined) ?? []).some((o) => o.toLowerCase() === address?.toLowerCase());
  const sig = address ? (`0x${address.slice(2).toLowerCase().padStart(64, '0')}${'0'.repeat(64)}01` as const) : '0x';
  const apply = async () => {
    for (const c of policy.calls) {
      await run(c.description, {
        address: d.curatorSafe!,
        abi: GnosisSafeAbi,
        functionName: 'execTransaction',
        args: [c.to, 0n, c.data, 0, 0n, 0n, 0n, '0x0000000000000000000000000000000000000000', '0x0000000000000000000000000000000000000000', sig],
      });
    }
    toast(`Policy applied: ${policy.calls.length} Roles calls through the Safe`);
  };
  const download = () => {
    const blob = new Blob([JSON.stringify(toSafeTransactionBuilder(policy, { chainId: d.chainId, avatar: d.curatorSafe!, roleName }), null, 2)], { type: 'application/json' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = `${roleName}-roles-policy.json`;
    a.click();
  };
  const tryApprove = async () => {
    try {
      await run('Role call: approve position manager', {
        address: d.zodiacRoles!,
        abi: rolesAbi,
        functionName: 'execTransactionWithRole',
        args: [d.token0, 0n, encodeApprove(d.v3PositionManager!), 0, policy.roleKey, true],
      });
    } catch (e) {
      toast(errorText(e), true);
    }
  };
  return (
    <div className="grid g5">
      <div className="grid" style={{ alignContent: 'start' }}>
        <div className="card">
          <h2>Curator Safe</h2>
          <div className="kv">
            <div className="k">Safe</div><div className="v mono">{d.curatorSafe}</div>
            <div className="k">Owners</div><div className="v mono">{((owners.data as Address[] | undefined) ?? []).map(short).join(', ')}</div>
            <div className="k">Roles modifier</div><div className="v mono">{short(d.zodiacRoles)} {enabled.data ? <span className="badge ok">enabled</span> : <span className="badge warn">not enabled</span>}</div>
            <div className="k">Holdings</div><div className="v">{fmt((safeBal0.data as bigint) ?? 0n, d.wethIsToken0 ? 18 : 6)} token0 · {fmt((safeBal1.data as bigint) ?? 0n, d.wethIsToken0 ? 6 : 18)} token1</div>
            <div className="k">Role</div><div className="v mono">{roleName} → member {short(v.curator)}</div>
          </div>
        </div>
        <div className="card">
          <h2>Coverage: which mandate rules bind the Safe</h2>
          {policy?.error && <p className="warnbox">{policy.error}</p>}
          {policy?.coverage?.map((c: any) => (
            <Check key={c.rule} pass={c.enforcement !== 'not-applicable'} rule={String(c.rule)} detail={`${ENFORCEMENT[c.enforcement]} · ${c.detail}`} />
          ))}
        </div>
      </div>
      <div className="grid" style={{ alignContent: 'start' }}>
        <div className="card">
          <h2>Compile &amp; apply</h2>
          <label className="muted">Uniswap v3 fee tiers</label>
          <input value={fees} onChange={(e) => setFees(e.target.value)} />
          <p className="muted" style={{ fontSize: 12 }}>
            {policy?.calls?.length ?? 0} Roles calls: scope the pair tokens, position manager and router; set the per-epoch and interval call
            allowances; assign the role.
          </p>
          <div className="row">
            <button className="btn primary" disabled={!isOwner || busy || !policy?.calls} onClick={apply}>Apply through the Safe</button>
            <button className="btn" disabled={!policy?.calls} onClick={download}>Safe Transaction Builder JSON</button>
          </div>
          {!isOwner && <p className="note" style={{ marginTop: 8 }}>Connect a Safe owner to apply (locally: the Curator account).</p>}
        </div>
        <div className="card">
          <h3>Exercise the role</h3>
          <p className="muted" style={{ fontSize: 12 }}>As the role member, calls go through <code>execTransactionWithRole</code>; anything outside the policy reverts with <code>ConditionViolation</code>.</p>
          <button className="btn" disabled={busy || !policy?.roleKey} onClick={tryApprove}>Approve the v3 position manager (allowed)</button>
        </div>
      </div>
    </div>
  );
}

function encodeApprove(spender: Address) {
  return `0x095ea7b3${spender.slice(2).toLowerCase().padStart(64, '0')}${'f'.repeat(64)}` as `0x${string}`;
}
