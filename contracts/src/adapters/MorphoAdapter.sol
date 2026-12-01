// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IAdapter} from "@morpho/vault-v2/interfaces/IAdapter.sol";
import {Mandate} from "../libraries/Types.sol";
import {Valuation} from "../libraries/Valuation.sol";
import {IPriceGuard, IQorvexRegistry, IPassportAttester} from "../interfaces/IQorvex.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";

interface IMorphoVaultV2Minimal {
    function asset() external view returns (address);
    function allocation(bytes32 id) external view returns (uint256);
    function owner() external view returns (address);
}

interface IAdapterQorvexVault {
    function poolKey() external view returns (PoolKey memory);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function valuesAt(uint160 sqrtPriceX96) external view returns (uint256 vaultValue, uint256 basketValue);
    function zapDeposit(uint256 amount0, uint256 amount1, uint256 minShares, address receiver) external returns (uint256);
    function requestWithdraw(
        uint256 shares,
        uint8 shareClass,
        address receiver,
        uint8 zapMode,
        uint256 minAmount0,
        uint256 minAmount1
    ) external returns (uint256);
}

/// @title MorphoAdapter
/// @notice Morpho Vault V2 adapter that lets a Morpho vault allocate its single asset into one Qorvex vault
/// (PRD §6 "MorphoAdapter", §7.8, §8.3).
///
///  - allocate: the parent vault has transferred `assets`; they are zapped into the Qorvex vault's two tokens
///    through the pool (inside one PoolManager unlock) and deposited. Optional passport-tier gate.
///  - deallocate: redeems just enough Qorvex shares, zapped back to the asset, for the parent to pull.
///    Exits follow the Qorvex vault's own rules: if the exit would be queued, deallocation reverts and the
///    Morpho vault keeps its own exit path (forceDeallocate / idle liquidity).
///  - realAssets: shares valued at the PriceGuard reference price, minus a haircut. It never reverts (Morpho
///    accrues interest through it): without price consensus it falls back to the TWAP and doubles the haircut.
contract MorphoAdapter is IAdapter {
    using SafeERC20 for IERC20;

    uint256 internal constant BPS = 10_000;

    address public immutable parentVault;
    IAdapterQorvexVault public immutable qorvexVault;
    IPriceGuard public immutable guard;
    IQorvexRegistry public immutable registry;
    IPassportAttester public immutable passport;
    ProtocolConfig public immutable config;
    IERC20 public immutable asset;
    bool public immutable assetIsToken0;
    bytes32 public immutable adapterId;

    uint8 public minTier;
    uint16 public haircutBps;
    uint16 public deallocBufferBps;

    event GateUpdated(uint8 minTier, uint16 haircutBps, uint16 deallocBufferBps);

    error NotParentVault();
    error NotParentOwner();
    error AssetNotInPair();
    error TierTooLow(uint8 tier, uint8 required);
    error ExitQueued(uint256 requestId);
    error InvalidParams();

    constructor(
        address _parentVault,
        IAdapterQorvexVault _qorvexVault,
        IPriceGuard _guard,
        IQorvexRegistry _registry,
        IPassportAttester _passport,
        ProtocolConfig _config,
        uint8 _minTier,
        uint16 _haircutBps
    ) {
        parentVault = _parentVault;
        qorvexVault = _qorvexVault;
        guard = _guard;
        registry = _registry;
        passport = _passport;
        config = _config;
        asset = IERC20(IMorphoVaultV2Minimal(_parentVault).asset());
        PoolKey memory key = _qorvexVault.poolKey();
        if (address(asset) == Currency.unwrap(key.currency0)) assetIsToken0 = true;
        else if (address(asset) != Currency.unwrap(key.currency1)) revert AssetNotInPair();
        adapterId = keccak256(abi.encode("this", address(this)));
        if (_haircutBps > 2_000) revert InvalidParams();
        minTier = _minTier;
        haircutBps = _haircutBps;
        deallocBufferBps = 100;
        asset.forceApprove(_parentVault, type(uint256).max);
        asset.forceApprove(address(_qorvexVault), type(uint256).max);
    }

    /// @notice Gate and valuation settings, owned by the Morpho vault's owner (its own timelocks apply upstream).
    function setParams(uint8 _minTier, uint16 _haircutBps, uint16 _deallocBufferBps) external {
        if (msg.sender != IMorphoVaultV2Minimal(parentVault).owner()) revert NotParentOwner();
        if (_haircutBps > 2_000 || _deallocBufferBps > 1_000) revert InvalidParams();
        minTier = _minTier;
        haircutBps = _haircutBps;
        deallocBufferBps = _deallocBufferBps;
        emit GateUpdated(_minTier, _haircutBps, _deallocBufferBps);
    }

    function ids() public view returns (bytes32[] memory a) {
        a = new bytes32[](1);
        a[0] = adapterId;
    }

    /// @inheritdoc IAdapter
    /// @param data Optional abi.encode(uint256 minShares).
    function allocate(bytes memory data, uint256 assets, bytes4, address)
        external
        returns (bytes32[] memory, int256)
    {
        if (msg.sender != parentVault) revert NotParentVault();
        uint8 tier = passport.tierOf(registry.curatorOf(address(qorvexVault)));
        if (tier < minTier) revert TierTooLow(tier, minTier);
        if (assets > 0) {
            uint256 minShares = data.length >= 32 ? abi.decode(data, (uint256)) : 0;
            (uint256 a0, uint256 a1) = assetIsToken0 ? (assets, uint256(0)) : (uint256(0), assets);
            qorvexVault.zapDeposit(a0, a1, minShares, address(this));
        }
        return (ids(), _change());
    }

    /// @inheritdoc IAdapter
    function deallocate(bytes memory, uint256 assets, bytes4, address) external returns (bytes32[] memory, int256) {
        if (msg.sender != parentVault) revert NotParentVault();
        uint256 idle = asset.balanceOf(address(this));
        if (assets > idle) {
            uint256 need = assets - idle;
            uint256 held = qorvexVault.balanceOf(address(this));
            (uint256 gross,) = _sharesValue(held);
            uint256 shares = gross == 0
                ? held
                : FullMath.mulDivRoundingUp(held, need * (BPS + deallocBufferBps), gross * BPS);
            if (shares > held) shares = held;
            (uint8 zapMode, uint256 min0, uint256 min1) = assetIsToken0 ? (uint8(1), need, uint256(0)) : (uint8(2), uint256(0), need);
            uint256 id = qorvexVault.requestWithdraw(shares, 0, address(this), zapMode, min0, min1);
            if (id != 0) revert ExitQueued(id);
        }
        return (ids(), _change());
    }

    /// @inheritdoc IAdapter
    function realAssets() public view returns (uint256) {
        uint256 held = qorvexVault.balanceOf(address(this));
        (uint256 gross, bool consensus) = _sharesValue(held);
        uint256 cut = consensus ? haircutBps : 2 * uint256(haircutBps);
        if (cut > BPS) cut = BPS;
        return asset.balanceOf(address(this)) + FullMath.mulDiv(gross, BPS - cut, BPS);
    }

    /// @notice Value of `shares` in asset units at the reference price (no haircut).
    function _sharesValue(uint256 shares) internal view returns (uint256 value, bool consensus) {
        uint256 supply = qorvexVault.totalSupply();
        if (shares == 0 || supply == 0) return (0, true);
        PoolKey memory key = qorvexVault.poolKey();
        Mandate memory m = registry.mandateOf(address(qorvexVault));
        uint160 ref;
        IPriceGuard.Consensus memory c = guard.consensus(key, m.priceToleranceBps, m.twapWindow);
        if (c.ok) {
            ref = c.refSqrtPriceX96;
            consensus = true;
        } else {
            (, , ref) = guard.spotTwap(key, config.exitPriceToleranceBps(), m.twapWindow);
        }
        (uint256 v,) = qorvexVault.valuesAt(ref); // token1 units
        uint256 v1 = FullMath.mulDiv(v, shares, supply);
        if (!assetIsToken0) return (v1, consensus);
        // token1 -> token0 at ref
        value = FullMath.mulDiv(FullMath.mulDiv(v1, Valuation.Q96, ref), Valuation.Q96, ref);
    }

    function _change() internal view returns (int256) {
        uint256 oldAllocation = IMorphoVaultV2Minimal(parentVault).allocation(adapterId);
        return int256(realAssets()) - int256(oldAllocation);
    }
}
