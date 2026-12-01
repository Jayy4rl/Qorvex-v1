// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {BeaconProxy} from "@openzeppelin/contracts/proxy/beacon/BeaconProxy.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {Mandate} from "./libraries/Types.sol";
import {IPriceGuard, IQorvexHook, IQorvexRegistry, IPassportAttester} from "./interfaces/IQorvex.sol";

interface IVaultInit {
    function initialize(PoolKey calldata key, string calldata name_, string calldata symbol_) external;
    function seedBond(uint256 amount0, uint256 amount1, address curator) external returns (uint256);
}

/// @title VaultFactory
/// @notice Creates Qorvex pools (with the canonical hook) and vaults (PRD §5, §7.1). Depositors check one flag,
/// `isVault`, instead of auditing each pool.
/// @dev Vaults are BeaconProxies: vault logic can be upgraded for all vaults at once by governance through the
/// protocol timelock that owns the beacon; the hook itself is immutable (PRD §14 current proposal).
contract VaultFactory {
    using SafeERC20 for IERC20;
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    struct Bond {
        uint256 amount0;
        uint256 amount1;
    }

    IPoolManager public immutable poolManager;
    IQorvexRegistry public immutable registry;
    IPriceGuard public guard;
    IPassportAttester public immutable passport;
    address public beacon;
    IQorvexHook public hook;
    address private immutable _deployer;

    mapping(address => bool) public isVault;
    address[] public allVaults;
    mapping(PoolId => address[]) internal _vaultsOfPool;

    event VaultCreated(
        address indexed vault, PoolId indexed poolId, address indexed curator, address curatorKey, address sentinel, uint16 feeBps
    );
    event PoolCreated(PoolId indexed poolId, uint160 sqrtPriceX96);

    error AlreadySet();
    error NotCanonicalHook();
    error NoOraclePrice();
    error BondRequired();

    constructor(IPoolManager _poolManager, IQorvexRegistry _registry, IPassportAttester _passport) {
        poolManager = _poolManager;
        registry = _registry;
        passport = _passport;
        _deployer = msg.sender;
    }

    /// @notice One-time wiring of the canonical hook, the price guard and the vault beacon. The hook is
    /// deployed after the factory because its CREATE2-mined constructor needs the factory address, and the
    /// guard reads the hook's TWAP.
    function initialize(IQorvexHook _hook, address _beacon, IPriceGuard _guard) external {
        if (msg.sender != _deployer || address(hook) != address(0)) revert AlreadySet();
        hook = _hook;
        beacon = _beacon;
        guard = _guard;
    }

    function vaultCount() external view returns (uint256) {
        return allVaults.length;
    }

    function vaultsOfPool(PoolId id) external view returns (address[] memory) {
        return _vaultsOfPool[id];
    }

    function getAllVaults() external view returns (address[] memory) {
        return allVaults;
    }

    /// @notice Create a vault, and its pool with the canonical hook if it does not exist yet.
    /// @param key Pool key; `key.hooks` must be the canonical QorvexHook, and the fee static.
    /// @param mandate The vault's published rulebook; must sit inside protocol bounds or this reverts.
    /// @param curatorKey Intent signing key (EOA, Safe or HSM-backed ERC-1271 signer).
    /// @param sentinel The vault's risk role (multisig, risk firm or protocol sentinel module).
    /// @param feeBps Performance fee on alpha (written into the mandate; protocol max applies).
    /// @param bond The curator's bond, deposited as the vault's first, junior shares.
    function createVault(
        PoolKey calldata key,
        Mandate calldata mandate,
        address curatorKey,
        address sentinel,
        uint16 feeBps,
        Bond calldata bond
    ) external returns (address vault) {
        if (address(key.hooks) != address(hook)) revert NotCanonicalHook();
        if (bond.amount0 == 0 && bond.amount1 == 0) revert BondRequired();
        PoolId id = key.toId();

        (uint160 sqrtPrice,,,) = poolManager.getSlot0(id);
        if (sqrtPrice == 0) {
            (bool ok, uint160 oracleSqrt) = guard.oracleSqrtPrice(id);
            if (!ok) revert NoOraclePrice();
            poolManager.initialize(key, oracleSqrt);
            emit PoolCreated(id, oracleSqrt);
        }

        Mandate memory m = mandate;
        m.performanceFeeBps = feeBps;

        vault = address(new BeaconProxy(beacon, ""));
        isVault[vault] = true;
        allVaults.push(vault);
        _vaultsOfPool[id].push(vault);

        hook.registerVault(key, vault);
        registry.registerVault(vault, msg.sender, curatorKey, sentinel, m);
        passport.registerVault(vault, msg.sender);
        string memory n = Strings.toString(allVaults.length);
        IVaultInit(vault).initialize(key, string.concat("Qorvex Vault #", n), string.concat("qVLT-", n));

        IERC20 t0 = IERC20(Currency.unwrap(key.currency0));
        IERC20 t1 = IERC20(Currency.unwrap(key.currency1));
        if (bond.amount0 > 0) {
            t0.safeTransferFrom(msg.sender, address(this), bond.amount0);
            t0.forceApprove(vault, bond.amount0);
        }
        if (bond.amount1 > 0) {
            t1.safeTransferFrom(msg.sender, address(this), bond.amount1);
            t1.forceApprove(vault, bond.amount1);
        }
        IVaultInit(vault).seedBond(bond.amount0, bond.amount1, msg.sender);
        // Refund anything the seed did not use (it takes both amounts in full on a first deposit).
        uint256 r0 = t0.balanceOf(address(this));
        uint256 r1 = t1.balanceOf(address(this));
        if (r0 > 0) t0.safeTransfer(msg.sender, r0);
        if (r1 > 0) t1.safeTransfer(msg.sender, r1);

        emit VaultCreated(vault, id, msg.sender, curatorKey, sentinel, feeBps);
    }
}
