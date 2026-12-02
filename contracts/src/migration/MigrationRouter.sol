// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";

/// @notice Uniswap v3 NonfungiblePositionManager; Aerodrome Slipstream's manager shares this ABI (its 5th
/// `positions` field is tickSpacing instead of fee, which the router does not read).
interface INonfungiblePositionManagerLike {
    struct DecreaseLiquidityParams {
        uint256 tokenId;
        uint128 liquidity;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function ownerOf(uint256 tokenId) external view returns (address);
    function decreaseLiquidity(DecreaseLiquidityParams calldata params) external payable returns (uint256, uint256);
    function collect(CollectParams calldata params) external payable returns (uint256, uint256);
    function burn(uint256 tokenId) external payable;
}

/// @notice Gamma Hypervisor (github.com/GammaStrategies/hypervisor).
interface IGammaHypervisor {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function withdraw(uint256 shares, address to, address from, uint256[4] calldata minAmounts)
        external
        returns (uint256 amount0, uint256 amount1);
}

/// @notice Arrakis V2 vault (github.com/ArrakisFinance/v2-core).
interface IArrakisV2 {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function burn(uint256 burnAmount, address receiver) external returns (uint256 amount0, uint256 amount1);
}

interface IMigrationVault {
    function poolKey() external view returns (PoolKey memory);
    function zapDeposit(uint256 amount0, uint256 amount1, uint256 minShares, address receiver) external returns (uint256);
}

interface IVaultRegistryFlag {
    function isVault(address) external view returns (bool);
}

/// @title MigrationRouter
/// @notice Moves an existing Uniswap v3, Uniswap v4 or Aerodrome Slipstream position into a Qorvex vault in one
/// transaction (PRD §6 "MigrationRouter", §7.9). The position is closed, fees collected, and everything is
/// deposited (zapped to the vault's ratio) for the owner; the HODL basket starts from the tokens migrated.
/// @dev The owner approves this router for the NFT first. Staked Aerodrome positions must be withdrawn from
/// their gauge by the owner (which pays out AERO to them) before migrating: gauges only accept the depositor.
contract MigrationRouter is Ownable2Step {
    using SafeERC20 for IERC20;

    enum Source {
        UNISWAP_V3,
        AERODROME_SLIPSTREAM
    }

    IVaultRegistryFlag public immutable factory;
    IPositionManager public immutable v4PositionManager;
    mapping(address => bool) public allowedV3Managers; // Uniswap v3 NPM, Aerodrome Slipstream NPM

    enum LpVaultKind {
        NONE,
        GAMMA,
        ARRAKIS_V2
    }

    /// @notice Liquidity-manager vaults whose shares can be migrated (allowlisted per vault address).
    mapping(address => LpVaultKind) public lpVaultKind;

    event ManagerAllowed(address indexed manager, bool allowed);
    event LpVaultAllowed(address indexed lpVault, LpVaultKind kind);
    event Migrated(
        address indexed owner,
        address indexed vault,
        address indexed manager,
        uint256 tokenId,
        uint256 amount0,
        uint256 amount1,
        uint256 shares
    );

    error NotOwner();
    error ManagerNotAllowed();
    error NotQorvexVault();
    error PairMismatch();
    error NativeNotSupported();

    constructor(address owner_, IVaultRegistryFlag _factory, IPositionManager _v4PositionManager) Ownable(owner_) {
        factory = _factory;
        v4PositionManager = _v4PositionManager;
    }

    function setManager(address manager, bool allowed) external onlyOwner {
        allowedV3Managers[manager] = allowed;
        emit ManagerAllowed(manager, allowed);
    }

    function setLpVault(address lpVault, LpVaultKind kind) external onlyOwner {
        lpVaultKind[lpVault] = kind;
        emit LpVaultAllowed(lpVault, kind);
    }

    /// @notice Migrate shares of an existing liquidity manager (Gamma Hypervisor or Arrakis V2) into a Qorvex
    /// vault in one transaction: the manager position is redeemed and everything deposited for the owner.
    function migrateLpVault(address lpVault, uint256 lpShares, address vault, uint256 minShares, uint256[4] calldata gammaMins)
        external
        returns (uint256 shares)
    {
        LpVaultKind kind = lpVaultKind[lpVault];
        if (kind == LpVaultKind.NONE) revert ManagerNotAllowed();
        (IERC20 t0, IERC20 t1) = _vaultTokens(vault);
        if (IArrakisV2(lpVault).token0() != address(t0) || IArrakisV2(lpVault).token1() != address(t1)) revert PairMismatch();
        IERC20(lpVault).safeTransferFrom(msg.sender, address(this), lpShares);
        uint256 b0 = t0.balanceOf(address(this));
        uint256 b1 = t1.balanceOf(address(this));
        if (kind == LpVaultKind.GAMMA) {
            IGammaHypervisor(lpVault).withdraw(lpShares, address(this), address(this), gammaMins);
        } else {
            IArrakisV2(lpVault).burn(lpShares, address(this));
        }
        uint256 a0 = t0.balanceOf(address(this)) - b0;
        uint256 a1 = t1.balanceOf(address(this)) - b1;
        shares = _deposit(vault, t0, t1, a0, a1, minShares);
        emit Migrated(msg.sender, vault, lpVault, lpShares, a0, a1, shares);
    }

    /// @notice Migrate a Uniswap v3 or Aerodrome Slipstream position NFT.
    function migrateV3(address manager, uint256 tokenId, address vault, uint256 minShares, uint256 deadline)
        external
        returns (uint256 shares)
    {
        if (!allowedV3Managers[manager]) revert ManagerNotAllowed();
        INonfungiblePositionManagerLike npm = INonfungiblePositionManagerLike(manager);
        if (npm.ownerOf(tokenId) != msg.sender) revert NotOwner();
        (IERC20 t0, IERC20 t1) = _vaultTokens(vault);

        (bytes memory raw) = _positions(manager, tokenId);
        (,, address token0, address token1,,,, uint128 liq) =
            abi.decode(raw, (uint96, address, address, address, int24, int24, int24, uint128));
        if (token0 != address(t0) || token1 != address(t1)) revert PairMismatch();

        uint256 b0 = t0.balanceOf(address(this));
        uint256 b1 = t1.balanceOf(address(this));
        if (liq > 0) {
            npm.decreaseLiquidity(INonfungiblePositionManagerLike.DecreaseLiquidityParams(tokenId, liq, 0, 0, deadline));
        }
        npm.collect(INonfungiblePositionManagerLike.CollectParams(tokenId, address(this), type(uint128).max, type(uint128).max));
        npm.burn(tokenId);
        uint256 a0 = t0.balanceOf(address(this)) - b0;
        uint256 a1 = t1.balanceOf(address(this)) - b1;
        shares = _deposit(vault, t0, t1, a0, a1, minShares);
        emit Migrated(msg.sender, vault, manager, tokenId, a0, a1, shares);
    }

    /// @notice Migrate a Uniswap v4 position NFT (ERC-20 pairs only).
    function migrateV4(uint256 tokenId, address vault, uint256 minShares, uint256 deadline) external returns (uint256 shares) {
        (IERC20 t0, IERC20 t1) = _vaultTokens(vault);
        if (IERC721Owner(address(v4PositionManager)).ownerOf(tokenId) != msg.sender) revert NotOwner();
        (PoolKey memory key,) = v4PositionManager.getPoolAndPositionInfo(tokenId);
        if (key.currency0.isAddressZero()) revert NativeNotSupported();
        if (Currency.unwrap(key.currency0) != address(t0) || Currency.unwrap(key.currency1) != address(t1)) {
            revert PairMismatch();
        }
        uint256 b0 = t0.balanceOf(address(this));
        uint256 b1 = t1.balanceOf(address(this));
        bytes memory actions = abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint128(0), uint128(0), bytes(""));
        params[1] = abi.encode(key.currency0, key.currency1, address(this));
        v4PositionManager.modifyLiquidities(abi.encode(actions, params), deadline);
        uint256 a0 = t0.balanceOf(address(this)) - b0;
        uint256 a1 = t1.balanceOf(address(this)) - b1;
        shares = _deposit(vault, t0, t1, a0, a1, minShares);
        emit Migrated(msg.sender, vault, address(v4PositionManager), tokenId, a0, a1, shares);
    }

    function _vaultTokens(address vault) internal view returns (IERC20, IERC20) {
        if (!factory.isVault(vault)) revert NotQorvexVault();
        PoolKey memory key = IMigrationVault(vault).poolKey();
        return (IERC20(Currency.unwrap(key.currency0)), IERC20(Currency.unwrap(key.currency1)));
    }

    function _positions(address manager, uint256 tokenId) internal view returns (bytes memory raw) {
        (bool ok, bytes memory ret) = manager.staticcall(abi.encodeWithSignature("positions(uint256)", tokenId));
        require(ok, "positions");
        raw = ret;
    }

    function _deposit(address vault, IERC20 t0, IERC20 t1, uint256 a0, uint256 a1, uint256 minShares)
        internal
        returns (uint256 shares)
    {
        uint256 b0 = t0.balanceOf(address(this)) - a0;
        uint256 b1 = t1.balanceOf(address(this)) - a1;
        t0.forceApprove(vault, a0);
        t1.forceApprove(vault, a1);
        shares = IMigrationVault(vault).zapDeposit(a0, a1, minShares, msg.sender);
        // Return whatever the zap refunded.
        uint256 r0 = t0.balanceOf(address(this)) - b0;
        uint256 r1 = t1.balanceOf(address(this)) - b1;
        if (r0 > 0) t0.safeTransfer(msg.sender, r0);
        if (r1 > 0) t1.safeTransfer(msg.sender, r1);
    }
}

interface IERC721Owner {
    function ownerOf(uint256 tokenId) external view returns (address);
}
