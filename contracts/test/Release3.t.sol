// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault} from "./utils/QorvexFixture.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IPermit2} from "permit2/src/interfaces/IPermit2.sol";
import {ExclusiveDutchOrderReactor} from "UniswapX/src/reactors/ExclusiveDutchOrderReactor.sol";
import {ExclusiveDutchOrder, ExclusiveDutchOrderLib, DutchOutput, DutchInput} from "UniswapX/src/lib/ExclusiveDutchOrderLib.sol";
import {OrderInfo, SignedOrder} from "UniswapX/src/base/ReactorStructs.sol";
import {IReactor} from "UniswapX/src/interfaces/IReactor.sol";
import {IValidationCallback} from "UniswapX/src/interfaces/IValidationCallback.sol";
import {ERC20 as SolmateERC20} from "solmate/src/tokens/ERC20.sol";

import {Mandate, RebalanceIntent} from "../src/libraries/Types.sol";
import {QorvexVaultBase} from "../src/vault/QorvexVaultBase.sol";
import {QorvexRegistry} from "../src/QorvexRegistry.sol";
import {MandateVoting} from "../src/governance/MandateVoting.sol";
import {TrancheManager} from "../src/classes/TrancheManager.sol";
import {QorvexFiller} from "../src/netting/QorvexFiller.sol";
import {RebalanceMath} from "../src/libraries/RebalanceMath.sol";
import {Valuation} from "../src/libraries/Valuation.sol";

contract VotingAndTipsTest is QorvexFixture {
    uint256 internal aliceShares;

    function setUp() public override {
        super.setUp();
        aliceShares = depositAs(alice, 10 ether, 30_000e6);
    }

    function _proposeLooser() internal returns (uint256 id) {
        Mandate memory m = defaultMandate();
        m.maxRebalancesPerEpoch = 12;
        vm.prank(curator);
        id = q.registry.proposeMandate(address(vault), m);
    }

    function test_voting_depositorsBlockRiskIncreasingChange() public {
        uint256 id = _proposeLooser();
        vm.startPrank(alice);
        vault.approve(address(q.voting), type(uint256).max);
        q.voting.object(id, aliceShares / 2); // > 20% of depositor-owned supply
        vm.stopPrank();
        assertTrue(q.voting.isBlocked(id));
        vm.warp(vm.getBlockTimestamp() + 48 hours);
        q.registry.executeMandate(id);
        assertEq(uint8(q.registry.getChange(id).status), uint8(QorvexRegistry.ChangeStatus.VETOED));
        assertEq(q.registry.mandateOf(address(vault)).maxRebalancesPerEpoch, 6);
        // locked shares come back any time, and the voter can exit right away
        vm.startPrank(alice);
        q.voting.unlock(id, aliceShares / 2);
        vault.requestWithdraw(vault.balanceOf(alice), 0);
        vm.stopPrank();
    }

    function test_voting_belowThresholdPasses() public {
        uint256 id = _proposeLooser();
        vm.startPrank(alice);
        vault.approve(address(q.voting), type(uint256).max);
        q.voting.object(id, aliceShares / 10);
        vm.stopPrank();
        assertFalse(q.voting.isBlocked(id));
        vm.warp(vm.getBlockTimestamp() + 48 hours);
        q.registry.executeMandate(id);
        assertEq(q.registry.mandateOf(address(vault)).maxRebalancesPerEpoch, 12);
    }

    function test_voting_curatorCannotVoteAndKeysAreNotVotable() public {
        uint256 id = _proposeLooser();
        vm.prank(curator);
        vm.expectRevert(MandateVoting.CuratorCannotVote.selector);
        q.voting.object(id, 1);
        vm.prank(curator);
        uint256 keyChange = q.registry.setCuratorKey(address(vault), makeAddr("k"));
        vm.prank(alice);
        vm.expectRevert(MandateVoting.NotVotable.selector);
        q.voting.object(keyChange, 1);
    }

    function _tipSig(RebalanceIntent memory i, uint256 tip) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(curatorKeyPk, q.verifier.tipDigest(i, tip));
        return abi.encodePacked(r, s, v);
    }

    function test_tip_paidFromCuratorEscrowToSubmitter() public {
        elapse(31 minutes, ETH_PRICE);
        // the curator funds tips with its own shares (part of its fee/bond capital, never vault assets)
        _fund(curator, 1 ether, 3000e6);
        (uint256 a0, uint256 a1) = amts(1 ether, 3000e6);
        vm.startPrank(curator);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        (uint256 cs,,) = vault.deposit(a0, a1, 0, 0, curator);
        vault.fundTips(cs);
        vm.stopPrank();
        assertEq(vault.tipShares(), cs);

        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        uint256 tip = 10e18;
        bytes memory sig = signIntent(i);
        bytes memory tipSig = _tipSig(i, tip);
        vm.prank(trader);
        vault.executeIntentWithOptions(i, sig, 0, tip, tipSig);
        assertEq(vault.balanceOf(trader), tip);
        assertEq(vault.tipShares(), cs - tip);
        assertGt(vault.liquidity(), 0);
    }

    function test_tip_forgedOrMismatchedSignatureRejected() public {
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        bytes memory tipSig = _tipSig(i, 1e18);
        vm.expectRevert(QorvexVaultBase.InvalidTip.selector);
        vault.executeIntentWithOptions(i, sig, 0, 2e18, tipSig); // signed for a different amount
    }

    function test_netting_onlyAllowlistedFiller() public {
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        vm.expectRevert(QorvexVaultBase.NotFiller.selector);
        vault.executeIntentWithOptions(i, sig, 1e18, 0, "");
    }
}

contract TrancheTest is QorvexFixture {
    TrancheManager internal tm;

    function setUp() public override {
        super.setUp();
        tm = q.classFactory.createTrancheManager(address(vault), 3000, 500);
        vm.startPrank(curator);
        q.registry.setClassModule(address(vault), 1, address(tm));
        q.registry.setClassModule(address(vault), 2, address(tm));
        vm.stopPrank();
    }

    function _depositClass(address who, uint8 c, uint256 wethAmt) internal returns (uint256 tokens) {
        _fund(who, wethAmt, wethAmt * 3000 / 1e12);
        (uint256 a0, uint256 a1) = amts(wethAmt, wethAmt * 3000 / 1e12);
        vm.startPrank(who);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vault.deposit(a0, a1, 0, c, who);
        vm.stopPrank();
        tokens = tm.tokenOf(c).balanceOf(who);
    }

    function test_tranche_depositsMintClassTokens() public {
        uint256 s = _depositClass(alice, 1, 5 ether);
        uint256 j = _depositClass(bob, 2, 2 ether);
        assertGt(s, 0);
        assertGt(j, 0);
        assertEq(vault.balanceOf(address(tm)), tm.pool(1) + tm.pool(2));
    }

    function test_tranche_unknownClassRejected() public {
        _fund(alice, 1 ether, 3000e6);
        (uint256 a0, uint256 a1) = amts(1 ether, 3000e6);
        vm.startPrank(alice);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vm.expectRevert(QorvexVaultBase.UnsupportedShareClass.selector);
        vault.deposit(a0, a1, 0, 4, alice);
        vm.stopPrank();
    }

    function test_tranche_juniorEarnsShareOfSeniorAlpha() public {
        _depositClass(alice, 1, 6 ether);
        _depositClass(bob, 2, 2 ether);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        for (uint256 k; k < 20; k++) {
            swapQorvex(true, wethIs0 ? 2 ether : 6_000e6);
            swapQorvex(false, wethIs0 ? 6_000e6 : 2 ether);
        }
        elapseSynced(1 days);
        uint256 seniorBefore = tm.pool(1);
        uint256 juniorBefore = tm.pool(2);
        vault.checkpoint();
        assertGt(vault.epochStartAlpha(), 1e18);
        tm.roll();
        assertLt(tm.pool(1), seniorBefore, "senior pays part of its alpha");
        assertGt(tm.pool(2), juniorBefore, "junior receives it");
    }

    function test_tranche_juniorCoversSeniorShortfall() public {
        _depositClass(alice, 1, 6 ether);
        _depositClass(bob, 2, 2 ether);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        moveQorvex(false, 200); // divergence loss, no fees: E < 1
        elapseSynced(1 days);
        uint256 seniorBefore = tm.pool(1);
        uint256 juniorBefore = tm.pool(2);
        vault.checkpoint();
        assertLt(vault.epochStartAlpha(), 1e18);
        tm.roll();
        assertGt(tm.pool(1), seniorBefore, "senior topped up");
        assertLt(tm.pool(2), juniorBefore, "junior absorbs the first loss");
    }

    function test_tranche_redeemThroughVault() public {
        uint256 s = _depositClass(alice, 1, 3 ether);
        uint256 w0 = weth.balanceOf(alice);
        vm.prank(alice);
        vault.requestWithdraw(s, 1);
        assertEq(tm.seniorToken().balanceOf(alice), 0);
        assertGt(weth.balanceOf(alice), w0);
        assertSolvent();
    }

    function test_tranche_onlyFactoryModulesAttach() public {
        vm.prank(curator);
        vm.expectRevert(QorvexRegistry.NotClassModule.selector);
        q.registry.setClassModule(address(vault), 3, address(0xdead));
    }
}

contract NettingFillerTest is QorvexFixture {
    ExclusiveDutchOrderReactor internal reactor;
    uint256 internal swapperPk = 0x5A11;
    address internal swapper;

    function _beforeDeploy() internal override {
        reactor = new ExclusiveDutchOrderReactor(IPermit2(permit2), address(0));
        xReactor = address(reactor);
    }

    function setUp() public override {
        super.setUp();
        swapper = vm.addr(swapperPk);
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
    }

    /// @dev UniswapX ExclusiveDutchOrder signed through Permit2 witness transfer.
    function _order(address inToken, uint256 inAmt, address outToken, uint256 outAmt, uint256 nonce)
        internal
        returns (SignedOrder memory so)
    {
        DutchOutput[] memory outs = new DutchOutput[](1);
        outs[0] = DutchOutput(outToken, outAmt, outAmt, swapper);
        ExclusiveDutchOrder memory o = ExclusiveDutchOrder({
            info: OrderInfo(IReactor(address(reactor)), swapper, nonce, block.timestamp + 600, IValidationCallback(address(0)), ""),
            decayStartTime: block.timestamp,
            decayEndTime: block.timestamp + 600,
            exclusiveFiller: address(0),
            exclusivityOverrideBps: 0,
            input: DutchInput(SolmateERC20(inToken), inAmt, inAmt),
            outputs: outs
        });
        bytes32 typeHash = keccak256(
            abi.encodePacked(
                "PermitWitnessTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline,",
                ExclusiveDutchOrderLib.PERMIT2_ORDER_TYPE
            )
        );
        bytes32 tokenPerm = keccak256(abi.encode(keccak256("TokenPermissions(address token,uint256 amount)"), inToken, inAmt));
        bytes32 structHash = keccak256(
            abi.encode(typeHash, tokenPerm, address(reactor), nonce, o.info.deadline, ExclusiveDutchOrderLib.hash(o))
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", IPermit2(permit2).DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(swapperPk, digest);
        so = SignedOrder(abi.encode(o), abi.encodePacked(r, s, v));
    }

    function _fundSwapper(address token, uint256 amt) internal {
        if (token == address(weth)) weth.mint(swapper, amt);
        else usdc.mint(swapper, amt);
        vm.prank(swapper);
        IERC20(token).approve(permit2, type(uint256).max);
    }

    function test_netting_rebalanceCrossedAgainstUniswapXOrder() public {
        // The bond + deposit sit idle: deploying them needs a swap of token X -> token Y. Find which.
        (int24 l, int24 u) = centredRange(300);
        (uint160 sp,,,) = _slot0();
        (bool zfo, uint256 need) = RebalanceMath.swapToRatio(
            vault.idle0(), vault.idle1(), sp, _sqrt(l), _sqrt(u)
        );
        assertGt(need, 0);
        (address vaultSells, address vaultBuys) = zfo ? (address(token0), address(token1)) : (address(token1), address(token0));
        // A UniswapX swapper wants exactly the opposite trade, paying 0.3% worse than fair.
        uint256 sellAmt = need / 2;
        uint256 fairIn = RebalanceMath.minOut(zfo, sellAmt, refSqrt(), 0); // what the vault's leg is worth
        uint256 swapperPays = fairIn * 10_030 / 10_000;
        _fundSwapper(vaultBuys, swapperPays);
        SignedOrder[] memory orders = new SignedOrder[](1);
        orders[0] = _order(vaultBuys, swapperPays, vaultSells, sellAmt, 1);

        RebalanceIntent memory i = makeIntent(l, u);
        i.minFeeOutBps = 5; // curator demands a 5 bps rebate on netted flow
        QorvexFiller.NetJob memory job = QorvexFiller.NetJob(address(vault), i, signIntent(i), sellAmt, 0, "");
        uint256 swapperGot = IERC20(vaultSells).balanceOf(swapper);
        q.filler.fillNetted(orders, job);

        assertEq(IERC20(vaultSells).balanceOf(swapper) - swapperGot, sellAmt, "swapper filled");
        assertGt(vault.liquidity(), 0, "rebalance executed");
        // filler kept the spread: swapper paid 30 bps over fair, vault got fair + 5 bps
        assertApproxEqRel(IERC20(vaultBuys).balanceOf(address(q.filler)), fairIn * 25 / 10_000, 0.05e18);
        assertSolvent();
    }

    function test_netting_rebateFloorEnforced() public {
        (int24 l, int24 u) = centredRange(300);
        (uint160 sp,,,) = _slot0();
        (bool zfo, uint256 need) = RebalanceMath.swapToRatio(vault.idle0(), vault.idle1(), sp, _sqrt(l), _sqrt(u));
        (address vaultSells, address vaultBuys) = zfo ? (address(token0), address(token1)) : (address(token1), address(token0));
        uint256 sellAmt = need / 2;
        uint256 fairIn = RebalanceMath.minOut(zfo, sellAmt, refSqrt(), 0);
        // swapper only pays 2 bps over fair: the filler cannot cover a 5 bps rebate and the whole fill reverts
        uint256 swapperPays = fairIn * 10_002 / 10_000;
        _fundSwapper(vaultBuys, swapperPays);
        SignedOrder[] memory orders = new SignedOrder[](1);
        orders[0] = _order(vaultBuys, swapperPays, vaultSells, sellAmt, 2);
        RebalanceIntent memory i = makeIntent(l, u);
        i.minFeeOutBps = 5;
        QorvexFiller.NetJob memory job = QorvexFiller.NetJob(address(vault), i, signIntent(i), sellAmt, 0, "");
        vm.expectRevert();
        q.filler.fillNetted(orders, job);
        assertFalse(q.verifier.nonceUsed(address(vault), i.nonce));
    }

    function test_filler_routesUniswapXFlowThroughQorvexPool() public {
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        _fundSwapper(address(weth), 1 ether);
        uint256 minUsdc = 2900e6;
        SignedOrder[] memory orders = new SignedOrder[](1);
        orders[0] = _order(address(weth), 1 ether, address(usdc), minUsdc, 3);
        (uint256 f0, uint256 f1) = _feesNow();
        q.filler.fillViaPool(orders, key);
        assertEq(usdc.balanceOf(swapper), minUsdc);
        (uint256 g0, uint256 g1) = _feesNow();
        assertGt(g0 + g1, f0 + f1, "the trade paid LP fees to the vault");
    }

    function test_filler_onlyOperatorsAndOnlyDuringJobs() public {
        SignedOrder[] memory orders = new SignedOrder[](0);
        vm.prank(alice);
        vm.expectRevert(QorvexFiller.NotOperator.selector);
        q.filler.fillViaPool(orders, key);
        vm.expectRevert(QorvexFiller.NoNetJob.selector);
        q.filler.onNettedFill(address(token0), 1, address(token1), 1);
    }

    function _feesNow() internal view returns (uint256, uint256) {
        (bool ok, bytes memory r) = address(vault).staticcall(abi.encodeWithSignature("pendingFees()"));
        require(ok);
        return abi.decode(r, (uint256, uint256));
    }

    function _slot0() internal view returns (uint160 s, int24 t, uint24 a, uint24 b) {
        (bool ok, bytes memory r) = address(pm).staticcall(abi.encodeWithSignature("extsload(bytes32)", _slot0Slot()));
        require(ok);
        uint256 w = uint256(abi.decode(r, (bytes32)));
        s = uint160(w);
        t; a; b;
    }

    function _slot0Slot() internal view returns (bytes32) {
        return keccak256(abi.encode(PoolIdLibrary.toId(key), uint256(6)));
    }

    function _sqrt(int24 t) internal pure returns (uint160) {
        return TickMathL.getSqrtPriceAtTick(t);
    }
}

import {TickMath as TickMathL} from "@uniswap/v4-core/src/libraries/TickMath.sol";
