// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IReactor} from "UniswapX/src/interfaces/IReactor.sol";
import {IReactorCallback} from "UniswapX/src/interfaces/IReactorCallback.sol";
import {ResolvedOrder, SignedOrder} from "UniswapX/src/base/ReactorStructs.sol";

import {RebalanceIntent} from "../libraries/Types.sol";
import {IQorvexNettingFiller} from "../interfaces/IQorvex.sol";

interface IFillerVault {
    function executeIntentWithOptions(
        RebalanceIntent calldata intent,
        bytes calldata signature,
        uint256 maxNetIn,
        uint256 tip,
        bytes calldata tipSignature
    ) external;
}

interface IFillerFactory {
    function isVault(address) external view returns (bool);
}

/// @title QorvexFiller
/// @notice UniswapX filler for Qorvex pools (PRD §5 "Qorvex filler", §7.10 netting, release 2/3).
///
/// Two fill modes, both inside the UniswapX reactor's callback:
///  - NET: cross a due curator rebalance against incoming UniswapX orders flowing the opposite way. The vault's
///    swap leg is filled off-pool by this contract at the reference price plus the intent's `minFeeOutBps`
///    rebate; swappers are paid with the tokens the vault sold. Only the net imbalance trades on the pool, and
///    the saved swap fee accrues to the vault as the rebate.
///  - POOL: route UniswapX interface order flow through a Qorvex pool (one PoolManager unlock), so traders'
///    fees go to Qorvex vault positions.
/// The operator keeps the spread between what swappers sign for and what the vault / pool demands.
contract QorvexFiller is IReactorCallback, IQorvexNettingFiller, IUnlockCallback, Ownable2Step {
    using SafeERC20 for IERC20;
    using TransientStateLibrary for IPoolManager;

    uint8 internal constant MODE_NET = 1;
    uint8 internal constant MODE_POOL = 2;
    /// @dev transient flag: a NET job is in progress (only then may vaults pull a netted fill)
    bytes32 internal constant NET_ACTIVE_SLOT = 0x2c4a1b1e8f4e6b5a7d0f9e3c2b1a0d9c8b7a6f5e4d3c2b1a0f9e8d7c6b5a4f30;

    struct NetJob {
        address vault;
        RebalanceIntent intent;
        bytes signature;
        uint256 maxNetIn;
        uint256 tip;
        bytes tipSignature;
    }

    IReactor public immutable reactor;
    IPoolManager public immutable poolManager;
    IFillerFactory public immutable vaultFactory;
    mapping(address => bool) public isOperator;

    event OperatorSet(address indexed operator, bool allowed);
    event NetFilled(address indexed vault, uint256 indexed nonce, address tokenIn, uint256 amountIn, address tokenOut, uint256 paid);
    event PoolFilled(bytes32 indexed orderHash, address tokenIn, uint256 amountIn, address tokenOut, uint256 amountOut);

    error NotOperator();
    error NotReactor();
    error NotVault();
    error NoNetJob();
    error InsufficientOutput(uint256 got, uint256 needed);

    constructor(address owner_, IReactor _reactor, IPoolManager _poolManager, IFillerFactory _vaultFactory) Ownable(owner_) {
        reactor = _reactor;
        poolManager = _poolManager;
        vaultFactory = _vaultFactory;
        isOperator[owner_] = true;
    }

    modifier onlyOperator() {
        if (!isOperator[msg.sender]) revert NotOperator();
        _;
    }

    function setOperator(address op, bool allowed) external onlyOwner {
        isOperator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    /// @notice Withdraw accumulated spread.
    function sweep(IERC20 token, address to, uint256 amount) external onlyOwner {
        token.safeTransfer(to, amount);
    }

    // ------------------------------------------------------------------ entry points

    /// @notice Net a due rebalance against UniswapX orders (orders must buy what the vault sells).
    function fillNetted(SignedOrder[] calldata orders, NetJob calldata job) external onlyOperator {
        reactor.executeBatchWithCallback(orders, abi.encode(MODE_NET, abi.encode(job)));
    }

    /// @notice Fill UniswapX orders by swapping through a Qorvex pool.
    function fillViaPool(SignedOrder[] calldata orders, PoolKey calldata key) external onlyOperator {
        reactor.executeBatchWithCallback(orders, abi.encode(MODE_POOL, abi.encode(key)));
    }

    // ------------------------------------------------------------------ callbacks

    /// @inheritdoc IReactorCallback
    function reactorCallback(ResolvedOrder[] memory orders, bytes memory callbackData) external {
        if (msg.sender != address(reactor)) revert NotReactor();
        (uint8 mode, bytes memory data) = abi.decode(callbackData, (uint8, bytes));
        if (mode == MODE_NET) {
            NetJob memory job = abi.decode(data, (NetJob));
            _setNetActive(true);
            IFillerVault(job.vault).executeIntentWithOptions(job.intent, job.signature, job.maxNetIn, job.tip, job.tipSignature);
            _setNetActive(false);
        } else {
            PoolKey memory key = abi.decode(data, (PoolKey));
            for (uint256 i; i < orders.length; i++) {
                ResolvedOrder memory o = orders[i];
                bool zeroForOne = address(o.input.token) == Currency.unwrap(key.currency0);
                bytes memory ret = poolManager.unlock(abi.encode(key, zeroForOne, o.input.amount));
                uint256 out = abi.decode(ret, (uint256));
                emit PoolFilled(o.hash, address(o.input.token), o.input.amount, o.outputs[0].token, out);
            }
        }
        // The reactor pulls every output from this contract after the callback.
        for (uint256 i; i < orders.length; i++) {
            for (uint256 j; j < orders[i].outputs.length; j++) {
                address t = orders[i].outputs[j].token;
                uint256 bal = IERC20(t).balanceOf(address(this));
                if (bal < orders[i].outputs[j].amount) revert InsufficientOutput(bal, orders[i].outputs[j].amount);
                IERC20(t).forceApprove(address(reactor), type(uint256).max);
            }
        }
    }

    /// @inheritdoc IQorvexNettingFiller
    function onNettedFill(address tokenIn, uint256 amountIn, address tokenOut, uint256 minOut) external {
        if (!_netActive()) revert NoNetJob();
        if (!vaultFactory.isVault(msg.sender)) revert NotVault();
        // Pay the vault its floor out of the swappers' inputs this contract now holds.
        IERC20(tokenOut).safeTransfer(msg.sender, minOut);
        emit NetFilled(msg.sender, 0, tokenIn, amountIn, tokenOut, minOut);
    }

    /// @inheritdoc IUnlockCallback
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotReactor();
        (PoolKey memory key, bool zeroForOne, uint256 amountIn) = abi.decode(data, (PoolKey, bool, uint256));
        BalanceDelta d = poolManager.swap(
            key,
            SwapParams(zeroForOne, -int256(amountIn), zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            ""
        );
        (Currency cin, Currency cout) = zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        uint256 owed = uint256(-poolManager.currencyDelta(address(this), cin));
        poolManager.sync(cin);
        IERC20(Currency.unwrap(cin)).safeTransfer(address(poolManager), owed);
        poolManager.settle();
        uint256 out = uint256(poolManager.currencyDelta(address(this), cout));
        poolManager.take(cout, address(this), out);
        d;
        return abi.encode(out);
    }

    function _setNetActive(bool on) internal {
        bytes32 slot = NET_ACTIVE_SLOT;
        assembly ("memory-safe") {
            tstore(slot, on)
        }
    }

    function _netActive() internal view returns (bool on) {
        bytes32 slot = NET_ACTIVE_SLOT;
        assembly ("memory-safe") {
            on := tload(slot)
        }
    }
}
