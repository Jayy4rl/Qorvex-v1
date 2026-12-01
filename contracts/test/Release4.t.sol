// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault} from "./utils/QorvexFixture.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MarketParams, IMorpho, Id} from "@morpho-blue/interfaces/IMorpho.sol";
import {MarketParamsLib} from "@morpho-blue/libraries/MarketParamsLib.sol";
import {Attestation} from "@eas/Common.sol";
import {CollateralOracle, ICollateralVault} from "../src/lending/CollateralOracle.sol";
import {IPriceGuard, IQorvexRegistry, IPassportAttester} from "../src/interfaces/IQorvex.sol";
import {PassportAttester} from "../src/PassportAttester.sol";
import {TrackRecordImporter} from "../src/brevis/TrackRecordImporter.sol";
import {BacktestVerifier} from "../src/brevis/BacktestVerifier.sol";

contract CollateralOracleTest is QorvexFixture {
    using MarketParamsLib for MarketParams;

    CollateralOracle internal oracle;
    IMorpho internal morpho;
    MarketParams internal mp;
    uint256 internal aliceShares;

    function setUp() public override {
        super.setUp();
        aliceShares = depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        oracle = new CollateralOracle(
            ICollateralVault(address(vault)), IPriceGuard(address(q.guard)), IQorvexRegistry(address(q.registry)), q.config, address(usdc), 500
        );
        morpho = IMorpho(deployCode("Morpho.sol:Morpho", abi.encode(address(this))));
        morpho.enableIrm(address(0));
        morpho.enableLltv(0.77e18);
        mp = MarketParams(address(usdc), address(vault), address(oracle), address(0), 0.77e18);
        morpho.createMarket(mp);
        usdc.mint(bob, 1_000_000e6);
        vm.startPrank(bob);
        usdc.approve(address(morpho), type(uint256).max);
        morpho.supply(mp, 500_000e6, 0, bob, "");
        vm.stopPrank();
    }

    function test_oracle_valuesSharesAtReferenceMinusHaircut() public view {
        (uint256 v, bool ok) = oracle.shareValue();
        assertTrue(ok);
        (uint256 vv,) = vault.valuesAt(refSqrt());
        uint256 fair = vv * 1e18 / vault.totalSupply();
        uint256 fairUsdc = wethIs0 ? fair : Valuation2.token1In0(fair, refSqrt());
        assertApproxEqRel(v, fairUsdc * 9500 / 10_000, 1e12);
        assertEq(oracle.price(), v * 1e18);
    }

    function test_oracle_borrowAgainstVaultShares() public {
        vm.startPrank(alice);
        vault.approve(address(morpho), type(uint256).max);
        morpho.supplyCollateral(mp, aliceShares, alice, "");
        (uint256 v,) = oracle.shareValue();
        uint256 maxBorrow = aliceShares * v / 1e18 * 77 / 100;
        morpho.borrow(mp, maxBorrow * 9 / 10, 0, alice, alice);
        vm.expectRevert(); // beyond LLTV
        morpho.borrow(mp, maxBorrow / 5, 0, alice, alice);
        vm.stopPrank();
        assertGt(usdc.balanceOf(alice), 0);
    }

    function test_oracle_ignoresSpotManipulation() public {
        uint256 before = oracle.price();
        moveQorvex(true, 150); // spot pushed 1.5% inside one block
        uint256 afterMove = oracle.price();
        // TWAP has not moved and the guard no longer agrees: the oracle falls back to the TWAP with a doubled
        // haircut, so a manipulator can only make shares look cheaper, never richer.
        assertLe(afterMove, before);
    }

    function test_oracle_donationsDoNotInflate() public {
        uint256 before = oracle.price();
        weth.mint(address(vault), 1_000 ether);
        assertEq(oracle.price(), before);
    }
}

library Valuation2 {
    function token1In0(uint256 a1, uint160 s) internal pure returns (uint256) {
        return a1 * (1 << 96) / s * (1 << 96) / s;
    }
}

contract PassportOpenStandardTest is QorvexFixture {
    address internal otherHook = makeAddr("otherHookProtocol");

    function _stats(uint64 ep, int256 ret) internal pure returns (IPassportAttester.EpochStats memory s) {
        s = IPassportAttester.EpochStats(ep, 1e18, ret, 0, 2, 0, 100_000e6);
    }

    function test_externalWriterAttestsIntoSharedSchema() public {
        q.passport.setWriter(otherHook, true);
        vm.prank(otherHook);
        bytes32 uid = q.passport.attestExternal(curator, makeAddr("theirVault"), 7, _stats(7, 40));
        Attestation memory a = eas.getAttestation(uid);
        assertEq(a.schema, q.passport.schemaUID());
        assertEq(a.recipient, curator);
        (PassportAttester.Passport memory p,) = q.passport.passportOf(curator);
        assertEq(p.epochs, 1);
    }

    function test_unapprovedWriterRejected() public {
        vm.expectRevert(PassportAttester.NotWriter.selector);
        q.passport.attestExternal(curator, makeAddr("x"), 1, _stats(1, 10));
    }

    function test_writerCannotSpoofQorvexVault() public {
        q.passport.setWriter(otherHook, true);
        vm.prank(otherHook);
        vm.expectRevert(PassportAttester.NotWriter.selector);
        q.passport.attestExternal(curator, address(vault), 1, _stats(1, 10));
    }

    /// @dev Brevis delivers a verified circuit output; the importer credits the curator's passport.
    function test_brevisImportedRecordRaisesTier() public {
        bytes32 vk = keccak256("trackrecord-circuit-vk");
        q.importer.setVk(vk, true);
        bytes memory out = abi.encodePacked(
            curator, uint64(10_000_000), uint64(20_000_000), uint32(60), int64(25), uint16(400), uint128(2_000_000e6)
        );
        vm.prank(brevisRequest);
        q.importer.brevisCallback(vk, out);
        (PassportAttester.Passport memory p, int256 avg) = q.passport.passportOf(curator);
        assertEq(p.epochs, 60);
        assertEq(avg, 25);
        assertEq(q.passport.tierOf(curator), 1); // Proven: 30+ epochs, alpha >= 0, drawdown <= 10%
        // overlapping ranges cannot be imported twice
        vm.prank(brevisRequest);
        vm.expectRevert();
        q.importer.brevisCallback(vk, out);
    }

    function test_brevisImportCapped() public {
        bytes32 vk = keccak256("vk");
        q.importer.setVk(vk, true);
        bytes memory out = abi.encodePacked(curator, uint64(1), uint64(2), uint32(500), int64(10), uint16(100), uint128(1e9));
        vm.prank(brevisRequest);
        q.importer.brevisCallback(vk, out);
        (PassportAttester.Passport memory p,) = q.passport.passportOf(curator);
        assertEq(p.epochs, 90, "imports capped at maxImportedEpochs");
    }

    function test_brevisOnlyFromBrevisRequestAndAllowedVk() public {
        bytes memory out = abi.encodePacked(curator, uint64(1), uint64(2), uint32(5), int64(10), uint16(100), uint128(1e9));
        vm.expectRevert(bytes("invalid caller"));
        q.importer.brevisCallback(bytes32(0), out);
        vm.prank(brevisRequest);
        vm.expectRevert();
        q.importer.brevisCallback(keccak256("unknown"), out);
    }

    function test_zkBacktestRecorded() public {
        bytes32 vk = keccak256("backtest-vk");
        q.backtests.setVk(vk, true);
        bytes32 commitment = keccak256("secret strategy params");
        bytes memory out = abi.encodePacked(
            commitment, keccak256("series"), keccak256("mandate"), uint32(42), int64(-35), uint16(250), uint32(2160)
        );
        vm.prank(brevisRequest);
        q.backtests.brevisCallback(vk, out);
        BacktestVerifier.Result[] memory r = q.backtests.results(commitment);
        assertEq(r.length, 1);
        assertEq(r[0].rebalances, 42);
        assertEq(r[0].alphaBps, -35);
        assertEq(r[0].points, 2160);
    }
}
