// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Mandate} from "../libraries/Types.sol";

/// @notice The vault surface the hook reads during liquidity callbacks (exit parity).
interface IQorvexVaultExitState {
    /// @notice Escrowed depositor shares whose liquidity has not yet been removed.
    function pendingSeniorShares() external view returns (uint256);
}

interface IQorvexHook {
    function observe(PoolId poolId, uint32 window) external view returns (bool ok, int24 tick);
    function poolCreatedAt(PoolId poolId) external view returns (uint32);
    function isPoolVault(PoolId poolId, address vault) external view returns (bool);
    function registerVault(PoolKey calldata key, address vault) external;
}

interface IPriceGuard {
    struct Consensus {
        bool ok;
        uint8 reason; // 0 ok, 1 no oracle, 2 stale oracle, 3 twap unavailable, 4 spot/twap, 5 spot/oracle, 6 twap/oracle
        int24 spotTick;
        int24 twapTick;
        int24 oracleTick;
        int24 refTick;
        uint160 refSqrtPriceX96;
    }

    function consensus(PoolKey calldata key, uint16 toleranceBps, uint32 twapWindow)
        external
        view
        returns (Consensus memory);
    function spotTwap(PoolKey calldata key, uint16 toleranceBps, uint32 twapWindow)
        external
        view
        returns (bool ok, int24 refTick, uint160 refSqrtPriceX96);
    function oracleSqrtPrice(PoolId poolId) external view returns (bool ok, uint160 sqrtPriceX96);
}

interface IQorvexRegistry {
    struct VaultInfo {
        address curator;
        address curatorKey;
        address sentinel;
        bool registered;
    }

    function mandateOf(address vault) external view returns (Mandate memory);
    function vaultInfo(address vault) external view returns (address curator, address curatorKey, address sentinel, bool registered);
    function curatorOf(address vault) external view returns (address);
    function curatorKeyOf(address vault) external view returns (address);
    function sentinelOf(address vault) external view returns (address);
    function registerVault(address vault, address curator, address curatorKey, address sentinel, Mandate calldata m)
        external;
    function classModuleOf(address vault, uint8 class_) external view returns (address);
}

/// @notice Share-class module (release 3): holds Standard shares for a class and issues the class token.
interface IShareClassModule {
    function vault() external view returns (address);
    /// @notice Called by the vault after minting `shares` Standard shares to the module for `receiver`.
    function onClassDeposit(uint8 class_, address receiver, uint256 shares, address depositor) external;
    /// @notice Called by the vault: burn `amount` class tokens of `owner_` and transfer the backing Standard
    /// shares to the vault (escrow for the exit). Returns the Standard shares delivered.
    function onClassWithdraw(uint8 class_, address owner_, uint256 amount) external returns (uint256 shares);
}

/// @notice Netting counterparty (release 3 Qorvex filler): pays the vault's rebalance leg off-pool.
interface IQorvexNettingFiller {
    /// @dev The vault has sent `amountIn` of `tokenIn`; transfer at least `minOut` of `tokenOut` to msg.sender.
    function onNettedFill(address tokenIn, uint256 amountIn, address tokenOut, uint256 minOut) external;
}

interface IPassportAttester {
    struct EpochStats {
        uint64 epoch;
        uint256 alphaIndex; // E, 1e18
        int256 epochReturnBps; // change of E over the epoch
        uint256 maxDrawdownBps; // drawdown of E from its all-time peak
        uint32 rebalanceCount;
        uint32 intentRejections;
        uint256 tvl; // token1 units, at the reference price
    }

    function attestEpoch(address vault, uint64 epoch, EpochStats calldata stats) external returns (bytes32 uid);
    function tierOf(address curator) external view returns (uint8);
    function tierCap(uint8 tier) external view returns (uint256);
    function registerVault(address vault, address curator) external;
}

interface IIntentVerifierLike {
    function consume(bytes calldata intentEncoded, bytes calldata signature) external;
}
