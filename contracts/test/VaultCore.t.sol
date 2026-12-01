// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault} from "./utils/QorvexFixture.sol";
import {PoolIdLibrary, PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Mandate, RebalanceIntent} from "../src/libraries/Types.sol";
import {MandateLib} from "../src/libraries/MandateLib.sol";
import {QorvexVaultBase} from "../src/vault/QorvexVaultBase.sol";
import {IntentVerifier} from "../src/IntentVerifier.sol";
import {VaultFactory} from "../src/VaultFactory.sol";
import {AlphaLedger} from "../src/libraries/AlphaLedger.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @notice Minimal ERC-1271 smart-account signer (stands in for a Safe / HSM-backed account).
contract SmartSigner is IERC1271 {
    address public immutable owner;

    constructor(address o) {
        owner = o;
    }

    function isValidSignature(bytes32 h, bytes calldata sig) external view returns (bytes4) {
        return ECDSA.recover(h, sig) == owner ? IERC1271.isValidSignature.selector : bytes4(0xffffffff);
    }
}

contract VaultCreationTest is QorvexFixture {
    function test_create_recordsVaultAndBond() public view {
        assertTrue(q.factory.isVault(address(vault)));
        assertEq(vault.balanceOf(address(vault)), vault.bondShares());
        assertEq(vault.totalSupply(), vault.bondShares());
        (address c, address k, address s, bool reg) = q.registry.vaultInfo(address(vault));
        assertEq(c, curator);
        assertEq(k, curatorKey);
        assertEq(s, address(q.sentinel));
        assertTrue(reg);
        // starts at the New tier with its capacity cap
        assertEq(q.passport.tierOf(curator), 0);
        assertGt(vault.capacityCap(), 0);
        assertEq(vault.highWaterMark(), 1e18);
    }

    function test_create_rejectsMandateOutsideBounds() public {
        Mandate memory m = defaultMandate();
        m.timelock = 12 hours; // below the 24h protocol minimum
        VaultFactory.Bond memory bond = _prepareCurator(bob);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(MandateLib.MandateOutOfBounds.selector, 20));
        q.factory.createVault(key, m, bob, bob, m.performanceFeeBps, bond);
    }

    function test_create_rejectsFeeAboveProtocolMax() public {
        Mandate memory m = defaultMandate();
        VaultFactory.Bond memory bond = _prepareCurator(bob);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(MandateLib.MandateOutOfBounds.selector, 18));
        q.factory.createVault(key, m, bob, bob, 2500, bond);
    }

    function test_create_rejectsNonCanonicalHook() public {
        PoolKey memory k = venueKey;
        Mandate memory m = defaultMandate();
        vm.expectRevert(VaultFactory.NotCanonicalHook.selector);
        q.factory.createVault(k, m, bob, bob, 1000, VaultFactory.Bond(1, 1));
    }

    function test_create_secondVaultSharesPool() public {
        address v2 = _createVault(bob, bob, defaultMandate());
        assertTrue(q.factory.isVault(v2));
        assertEq(q.factory.vaultsOfPool(PoolIdLibrary.toId(key)).length, 2);
    }
}

contract VaultDepositTest is QorvexFixture {
    function test_deposit_proRataAndBasket() public {
        uint256 supply0 = vault.totalSupply();
        (uint256 t0, uint256 t1) = vault.totalsAt(refSqrt());
        uint256 s = depositAs(alice, 2 ether, 6000e6);
        // shares are pro rata (rounded down) and amounts taken in the vault's own ratio (rounded up)
        assertApproxEqRel(s, supply0 * 2, 0.001e18);
        (uint256 n0, uint256 n1) = vault.totalsAt(refSqrt());
        assertApproxEqRel((n0 - t0) * supply0, t0 * s, 1e12);
        assertApproxEqRel((n1 - t1) * supply0, t1 * s, 1e12);
        // E unchanged by a deposit (equalisation)
        (uint256 v, uint256 b) = vault.valuesAt(refSqrt());
        assertApproxEqRel(AlphaLedger.index(v, b), 1e18, 1e12);
        assertSolvent();
    }

    function test_deposit_refundsUnusedSide() public {
        uint256 wBefore = 5 ether;
        _fund(alice, wBefore, 6000e6);
        (uint256 a0, uint256 a1) = amts(wBefore, 6000e6);
        vm.startPrank(alice);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        (, uint256 u0, uint256 u1) = vault.deposit(a0, a1, 0, 0, alice);
        vm.stopPrank();
        // WETH was the excess: only ~2 WETH used for 6000 USDC
        (uint256 usedWeth, uint256 usedUsdc) = wethIs0 ? (u0, u1) : (u1, u0);
        assertApproxEqRel(usedWeth, 2 ether, 0.001e18);
        assertApproxEqRel(usedUsdc, 6000e6, 0.001e18);
        assertEq(weth.balanceOf(alice), wBefore - usedWeth);
    }

    function test_deposit_minSharesSlippage() public {
        _fund(alice, 1 ether, 3000e6);
        (uint256 a0, uint256 a1) = amts(1 ether, 3000e6);
        vm.startPrank(alice);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vm.expectRevert(QorvexVaultBase.SlippageExceeded.selector);
        vault.deposit(a0, a1, type(uint128).max, 0, alice);
        vm.stopPrank();
    }

    function test_deposit_revertsOnPriceDisagreement() public {
        pushPrice(3100e18);
        _fund(alice, 1 ether, 3000e6);
        (uint256 a0, uint256 a1) = amts(1 ether, 3000e6);
        vm.startPrank(alice);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(QorvexVaultBase.PriceDisagreement.selector, uint8(5)));
        vault.deposit(a0, a1, 0, 0, alice);
        vm.stopPrank();
    }

    function test_deposit_capacityCap() public {
        // bond is 1 ETH + 3000 USDC (~6000 USD); a 3% minimum bond supports ~200k TVL
        _fund(alice, 100 ether, 300_000e6);
        (uint256 a0, uint256 a1) = amts(100 ether, 300_000e6);
        vm.startPrank(alice);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vm.expectRevert();
        vault.deposit(a0, a1, 0, 0, alice);
        vm.stopPrank();
    }

    function test_deposit_unsupportedShareClass() public {
        vm.expectRevert(QorvexVaultBase.UnsupportedShareClass.selector);
        vault.deposit(1, 1, 0, 3, alice);
    }

    function test_deposit_donationsDoNotMoveSharePrice() public {
        depositAs(alice, 1 ether, 3000e6);
        (uint256 t0, uint256 t1) = vault.totalsAt(refSqrt());
        weth.mint(address(vault), 50 ether); // direct transfer
        (uint256 n0, uint256 n1) = vault.totalsAt(refSqrt());
        assertEq(t0, n0);
        assertEq(t1, n1);
    }

    function test_zapDeposit_singleToken() public {
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        _fund(alice, 0, 6000e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), type(uint256).max);
        (uint256 a0, uint256 a1) = amts(0, 6000e6);
        uint256 s = vault.zapDeposit(a0, a1, 0, alice);
        vm.stopPrank();
        assertGt(s, 0);
        // value received ~= value paid (minus venue fee/impact), and leftovers refunded
        (uint256 v,) = vault.valuesAt(refSqrt());
        uint256 mine = v * s / vault.totalSupply();
        uint256 paid = wethIs0 ? 6000e6 : 2 ether;
        assertApproxEqRel(mine, paid, 0.005e18);
        assertSolvent();
    }
}

contract VaultIntentTest is QorvexFixture {
    using PoolIdLibrary for PoolKey;

    function setUp() public override {
        super.setUp();
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
    }

    function test_intent_executesAndDeploysLiquidity() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        vm.prank(trader); // any submitter
        vault.executeIntent(i, sig);
        assertEq(vault.tickLower(), l);
        assertEq(vault.tickUpper(), u);
        assertGt(vault.liquidity(), 0);
        assertEq(vault.rebalancesThisEpoch(), 1);
        assertTrue(q.verifier.nonceUsed(address(vault), i.nonce));
        // most capital is deployed; residue stays idle
        (uint256 t0, uint256 t1) = vault.totalsAt(refSqrt());
        assertLt(vault.idle0() * 100, t0 * 5 + 1);
        assertLt(vault.idle1() * 100, t1 * 5 + 1);
        assertSolvent();
    }

    function test_intent_replayFails() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        vault.executeIntent(i, sig);
        elapse(2 hours, ETH_PRICE);
        vm.expectRevert(abi.encodeWithSelector(IntentVerifier.IntentInvalid.selector, IntentVerifier.Status.NONCE_USED));
        vault.executeIntent(i, sig);
    }

    function test_intent_wrongSignerFails() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory badSig = signIntentWith(0xBAD, i);
        vm.expectRevert(abi.encodeWithSelector(IntentVerifier.IntentInvalid.selector, IntentVerifier.Status.BAD_SIGNATURE));
        vault.executeIntent(i, badSig);
    }

    function test_intent_tamperedFieldBreaksSignature() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        i.tickUpper += 10;
        vm.expectRevert(abi.encodeWithSelector(IntentVerifier.IntentInvalid.selector, IntentVerifier.Status.BAD_SIGNATURE));
        vault.executeIntent(i, sig);
    }

    function test_intent_validityWindow() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        i.validAfter = uint64(vm.getBlockTimestamp() + 100);
        bytes memory sig = signIntent(i);
        vm.expectRevert(abi.encodeWithSelector(IntentVerifier.IntentInvalid.selector, IntentVerifier.Status.NOT_YET_VALID));
        vault.executeIntent(i, sig);
        RebalanceIntent memory j = makeIntent(l, u);
        j.validUntil = uint64(vm.getBlockTimestamp() - 1);
        bytes memory sig2 = signIntent(j);
        vm.expectRevert(abi.encodeWithSelector(IntentVerifier.IntentInvalid.selector, IntentVerifier.Status.EXPIRED));
        vault.executeIntent(j, sig2);
    }

    function test_intent_mandateRangeWidth() public {
        (int24 l, int24 u) = centredRange(100); // 200 ticks < 400 minimum
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        vm.expectRevert(abi.encodeWithSelector(QorvexVaultBase.RangeWidth.selector, uint256(200)));
        vault.executeIntent(i, sig);
    }

    function test_intent_mandateOffCentre() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l + 250, u + 250); // ref sits near the lower edge
        bytes memory sig = signIntent(i);
        vm.expectRevert();
        vault.executeIntent(i, sig);
    }

    function test_intent_mandateFrequency() public {
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        vm.warp(vm.getBlockTimestamp() + 10 minutes);
        RebalanceIntent memory i = makeIntent(l - 10, u - 10);
        bytes memory sig = signIntent(i);
        vm.expectRevert();
        vault.executeIntent(i, sig);
    }

    function test_intent_mandateMoveTooLarge() public {
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        elapse(61 minutes, ETH_PRICE);
        // narrowing hard keeps overlap but a jump to a disjoint-ish wide range moves > 50% of liquidity
        RebalanceIntent memory i = makeIntent(l - 1700, u + 1700);
        bytes memory sig = signIntent(i);
        vm.expectRevert();
        vault.executeIntent(i, sig);
    }

    function test_intent_slippageAboveMandate() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        i.maxSlippageBps = 80; // mandate price tolerance is 50
        bytes memory sig = signIntent(i);
        vm.expectRevert(QorvexVaultBase.SlippageAboveMandate.selector);
        vault.executeIntent(i, sig);
    }

    function test_intent_nettingFloorUnsupported() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        i.minFeeOutBps = 5;
        bytes memory sig = signIntent(i);
        vm.expectRevert(QorvexVaultBase.NettingUnavailable.selector);
        vault.executeIntent(i, sig);
    }

    function test_intent_priceDisagreementReverts_nonceStaysUnused() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        pushPrice(3150e18);
        vm.expectRevert();
        vault.executeIntent(i, sig);
        assertFalse(q.verifier.nonceUsed(address(vault), i.nonce));
        pushPrice(ETH_PRICE);
        vault.executeIntent(i, sig); // resubmittable while valid
    }

    function test_intent_reportRejectionCountsAndBurnsNonce() public {
        (int24 l, int24 u) = centredRange(100);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        bool executed = vault.reportRejectedIntent(i, sig);
        assertFalse(executed);
        assertEq(vault.rejectionsThisEpoch(), 1);
        assertTrue(q.verifier.nonceUsed(address(vault), i.nonce));
    }

    function test_intent_reportRejectionIgnoresNonMandateFailures() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntentWith(0xBAD, i);
        vm.expectRevert();
        vault.reportRejectedIntent(i, sig);
    }

    function test_intent_reportRejectionExecutesValidIntent() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        assertTrue(vault.reportRejectedIntent(i, signIntent(i)));
        assertGt(vault.liquidity(), 0);
    }

    function test_intent_erc1271SmartAccountKey() public {
        SmartSigner safe = new SmartSigner(vm.addr(0x5AFE));
        address v2 = _createVault(bob, address(safe), defaultMandate());
        vault = IVault(v2);
        depositAs(alice, 5 ether, 15_000e6);
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        vault.executeIntent(i, signIntentWith(0x5AFE, i));
        assertGt(vault.liquidity(), 0);
    }

    function test_intent_wrongVaultOrPool() public {
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        i.poolId = bytes32(uint256(1));
        bytes memory sig = signIntent(i);
        vm.expectRevert(QorvexVaultBase.WrongVault.selector);
        vault.executeIntent(i, sig);
    }

    function test_intent_reRatiosAfterPriceMove() public {
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        // traders push the price ~1.5%; the oracle follows the market
        moveQorvex(false, 150);
        elapseSynced(61 minutes);
        (int24 l2, int24 u2) = centredRange(300);
        assertTrue(l2 != l);
        rebalanceTo(l2, u2);
        assertEq(vault.tickLower(), l2);
        assertSolvent();
    }
}
