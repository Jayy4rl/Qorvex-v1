// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";

interface IVotingRegistry {
    struct Change {
        address vault;
        uint8 kind;
        uint8 status;
        uint64 eta;
        address proposer;
        bytes data;
    }

    function getChange(uint256 id) external view returns (Change memory);
    function curatorOf(address vault) external view returns (address);
}

interface IVotingVault {
    function totalSupply() external view returns (uint256);
    function bondShares() external view returns (uint256);
    function tipShares() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

/// @title MandateVoting
/// @notice Depositor votes on mandate changes (PRD §3: depositors "vote on mandate changes they care about").
///
/// While a risk-increasing change waits out its timelock, depositors can object by locking vault shares here.
/// If objections reach `thresholdBps` of the depositor-owned supply (excluding the curator's bond, tip escrow and
/// the curator's own shares) when the change becomes executable, the registry refuses to apply it.
/// Locked shares keep their full economic exposure and can be unlocked at any time (instantly), so voting never
/// blocks an exit: unlock, then withdraw.
contract MandateVoting is Ownable2Step {
    using SafeERC20 for IERC20;

    uint8 internal constant STATUS_QUEUED = 1;
    uint8 internal constant KIND_CURATOR_KEY = 1;

    IVotingRegistry public immutable registry;
    uint16 public thresholdBps;

    mapping(uint256 changeId => uint256) public objectionShares;
    mapping(uint256 changeId => mapping(address voter => uint256)) public lockedBy;

    event Objected(uint256 indexed changeId, address indexed voter, uint256 shares, uint256 total);
    event Unlocked(uint256 indexed changeId, address indexed voter, uint256 shares, uint256 total);
    event ThresholdSet(uint16 thresholdBps);

    error NotVotable();
    error CuratorCannotVote();
    error InvalidThreshold();

    constructor(address governance, IVotingRegistry _registry, uint16 _thresholdBps) Ownable(governance) {
        registry = _registry;
        _setThreshold(_thresholdBps);
    }

    function setThreshold(uint16 bps) external onlyOwner {
        _setThreshold(bps);
    }

    function _setThreshold(uint16 bps) internal {
        if (bps == 0 || bps > 10_000) revert InvalidThreshold();
        thresholdBps = bps;
        emit ThresholdSet(bps);
    }

    /// @notice Lock `shares` of the vault against a queued mandate or curator change.
    function object(uint256 changeId, uint256 shares) external {
        IVotingRegistry.Change memory c = registry.getChange(changeId);
        if (c.status != STATUS_QUEUED || c.kind == KIND_CURATOR_KEY || block.timestamp >= c.eta) revert NotVotable();
        if (msg.sender == registry.curatorOf(c.vault)) revert CuratorCannotVote();
        IERC20(c.vault).safeTransferFrom(msg.sender, address(this), shares);
        lockedBy[changeId][msg.sender] += shares;
        objectionShares[changeId] += shares;
        emit Objected(changeId, msg.sender, shares, objectionShares[changeId]);
    }

    /// @notice Take locked shares back (any time; removes their weight while the change is still pending).
    function unlock(uint256 changeId, uint256 shares) external {
        lockedBy[changeId][msg.sender] -= shares;
        objectionShares[changeId] -= shares;
        IERC20(registry.getChange(changeId).vault).safeTransfer(msg.sender, shares);
        emit Unlocked(changeId, msg.sender, shares, objectionShares[changeId]);
    }

    /// @notice Depositor-owned supply: everything except curator bond, tip escrow and curator-held shares.
    function eligibleSupply(address vault) public view returns (uint256) {
        IVotingVault v = IVotingVault(vault);
        uint256 excluded = v.bondShares() + v.tipShares() + v.balanceOf(registry.curatorOf(vault));
        uint256 s = v.totalSupply();
        return s > excluded ? s - excluded : 0;
    }

    /// @notice Objection weight in bps of the eligible supply.
    function objectionBps(uint256 changeId) public view returns (uint256) {
        uint256 e = eligibleSupply(registry.getChange(changeId).vault);
        return e == 0 ? 0 : objectionShares[changeId] * 10_000 / e;
    }

    function isBlocked(uint256 changeId) external view returns (bool) {
        return objectionBps(changeId) >= thresholdBps;
    }
}
