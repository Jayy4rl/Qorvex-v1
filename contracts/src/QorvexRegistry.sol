// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Mandate} from "./libraries/Types.sol";
import {MandateLib, ProtocolBounds} from "./libraries/MandateLib.sol";
import {ProtocolConfig} from "./governance/ProtocolConfig.sol";

interface IVaultMandateHooks {
    function settleFeesForMandateChange() external returns (bool settled);
}

interface IMandateVoting {
    function isBlocked(uint256 changeId) external view returns (bool);
}

interface IClassModule {
    function vault() external view returns (address);
}

/// @title QorvexRegistry
/// @notice Each vault's mandate, curator, curator signing key and sentinel (PRD §5, §6, §12).
///
/// Changes are queued behind the vault's timelock; risk-reducing mandate changes apply at once.
/// The sentinel can veto anything queued. Withdrawals stay open throughout (they never read this queue).
contract QorvexRegistry {
    using MandateLib for Mandate;

    enum ChangeKind {
        MANDATE,
        CURATOR_KEY,
        CURATOR_REPLACEMENT
    }

    enum ChangeStatus {
        NONE,
        QUEUED,
        EXECUTED,
        VETOED,
        CANCELLED
    }

    struct VaultInfo {
        address curator; // operator and fee recipient
        address curatorKey; // EOA or ERC-1271 signer of rebalance intents (may be a cold key / Safe / HSM)
        address sentinel;
        bool registered;
    }

    struct Change {
        address vault;
        ChangeKind kind;
        ChangeStatus status;
        uint64 eta;
        address proposer;
        bytes data;
    }

    ProtocolConfig public immutable config;
    address public factory;
    /// @notice Depositor voting (PRD §3). Changes depositors object to past the threshold are not applied.
    IMandateVoting public voting;
    /// @notice Share-class modules per vault (release 3): 1 senior, 2 junior, 3 verified senior, 4 hedged.
    mapping(address vault => mapping(uint8 class_ => address)) public classModuleOf;
    address private immutable _deployer;

    mapping(address => VaultInfo) public vaultInfo;
    mapping(address => Mandate) internal _mandates;
    Change[] internal _changes;

    event VaultRegistered(address indexed vault, address indexed curator, address curatorKey, address sentinel);
    event MandateApplied(address indexed vault, bytes32 mandateHash, bool immediate, Mandate mandate);
    event ChangeQueued(uint256 indexed id, address indexed vault, ChangeKind kind, uint64 eta, bytes data);
    event ChangeExecuted(uint256 indexed id, address indexed vault, ChangeKind kind);
    event ChangeVetoed(uint256 indexed id, address indexed vault, address sentinel);
    event ChangeCancelled(uint256 indexed id, address indexed vault);
    event CuratorKeyUpdated(address indexed vault, address key);
    event CuratorReplaced(address indexed vault, address curator, address key);
    event ChangeBlockedByDepositors(uint256 indexed id, address indexed vault);
    event ClassModuleSet(address indexed vault, uint8 indexed class_, address module);

    error NotFactory();
    error AlreadySet();
    error NotCurator();
    error NotSentinel();
    error NotRegistered();
    error NotQueued();
    error TimelockActive(uint64 eta);
    error SentinelMayOnlyReduceRisk();
    error FeeSettlementRequired();
    error ZeroAddress();
    error NotClassModule();

    constructor(ProtocolConfig _config) {
        config = _config;
        _deployer = msg.sender;
    }

    function setFactory(address f) external {
        if (msg.sender != _deployer || factory != address(0)) revert AlreadySet();
        factory = f;
    }

    function setVoting(IMandateVoting v) external {
        if (msg.sender != _deployer || address(voting) != address(0)) revert AlreadySet();
        voting = v;
    }

    /// @notice Attach a governance-approved share-class module to a vault. Curator only; set once per class.
    /// Adding a class never changes the Standard class, so no timelock is needed.
    function setClassModule(address vault, uint8 class_, address module) external {
        VaultInfo memory info = _info(vault);
        if (msg.sender != info.curator) revert NotCurator();
        if (class_ == 0 || classModuleOf[vault][class_] != address(0)) revert AlreadySet();
        if (!config.isClassModule(module) || IClassModule(module).vault() != vault) revert NotClassModule();
        classModuleOf[vault][class_] = module;
        emit ClassModuleSet(vault, class_, module);
    }

    // ------------------------------------------------------------------ views

    function mandateOf(address vault) external view returns (Mandate memory) {
        return _mandates[vault];
    }

    function curatorOf(address vault) external view returns (address) {
        return vaultInfo[vault].curator;
    }

    function curatorKeyOf(address vault) external view returns (address) {
        return vaultInfo[vault].curatorKey;
    }

    function sentinelOf(address vault) external view returns (address) {
        return vaultInfo[vault].sentinel;
    }

    function changeCount() external view returns (uint256) {
        return _changes.length;
    }

    function getChange(uint256 id) external view returns (Change memory) {
        return _changes[id];
    }

    /// @notice Queued mandate proposals decode as Mandate; key changes as address; replacements as (address,address).
    function pendingMandate(uint256 id) external view returns (Mandate memory m) {
        Change storage c = _changes[id];
        if (c.kind == ChangeKind.MANDATE) m = abi.decode(c.data, (Mandate));
    }

    // ------------------------------------------------------------------ registration

    function registerVault(address vault, address curator, address curatorKey, address sentinel, Mandate calldata m)
        external
    {
        if (msg.sender != factory) revert NotFactory();
        if (curator == address(0) || curatorKey == address(0) || sentinel == address(0)) revert ZeroAddress();
        m.validate(config.bounds());
        vaultInfo[vault] = VaultInfo(curator, curatorKey, sentinel, true);
        _mandates[vault] = m;
        emit VaultRegistered(vault, curator, curatorKey, sentinel);
        emit MandateApplied(vault, m.hash(), true, m);
    }

    // ------------------------------------------------------------------ mandate changes (PRD §7.7)

    /// @notice Propose new mandate parameters. Risk-reducing changes apply immediately; anything else is
    /// queued for the vault timelock. The curator or the sentinel may propose; the sentinel only risk-reducing.
    /// @return id Change id (also emitted for immediate changes, with status EXECUTED).
    function proposeMandate(address vault, Mandate calldata m) external returns (uint256 id) {
        VaultInfo memory info = _info(vault);
        bool isCurator = msg.sender == info.curator;
        if (!isCurator && msg.sender != info.sentinel) revert NotCurator();
        m.validate(config.bounds());

        Mandate memory current = _mandates[vault];
        id = _changes.length;
        if (current.isRiskReducing(m)) {
            _changes.push(Change(vault, ChangeKind.MANDATE, ChangeStatus.EXECUTED, uint64(block.timestamp), msg.sender, abi.encode(m)));
            _applyMandate(vault, current, m, true);
            emit ChangeExecuted(id, vault, ChangeKind.MANDATE);
        } else {
            if (!isCurator) revert SentinelMayOnlyReduceRisk();
            uint64 eta = uint64(block.timestamp) + current.timelock;
            _queue(vault, ChangeKind.MANDATE, eta, abi.encode(m));
        }
    }

    /// @notice Execute any queued change once its timelock has passed. Callable by anyone.
    function executeMandate(uint256 id) external {
        Change storage c = _changes[id];
        if (c.status != ChangeStatus.QUEUED) revert NotQueued();
        if (block.timestamp < c.eta) revert TimelockActive(c.eta);
        address vault = c.vault;
        // Depositors who objected past the threshold block mandate changes and curator replacements.
        if (c.kind != ChangeKind.CURATOR_KEY && address(voting) != address(0) && voting.isBlocked(id)) {
            c.status = ChangeStatus.VETOED;
            emit ChangeBlockedByDepositors(id, vault);
            return;
        }
        c.status = ChangeStatus.EXECUTED;

        if (c.kind == ChangeKind.MANDATE) {
            Mandate memory m = abi.decode(c.data, (Mandate));
            // Bounds may have tightened while the change waited.
            MandateLib.validate(m, config.bounds());
            _applyMandate(vault, _mandates[vault], m, false);
        } else if (c.kind == ChangeKind.CURATOR_KEY) {
            address key = abi.decode(c.data, (address));
            vaultInfo[vault].curatorKey = key;
            emit CuratorKeyUpdated(vault, key);
        } else {
            (address curator, address key) = abi.decode(c.data, (address, address));
            vaultInfo[vault].curator = curator;
            vaultInfo[vault].curatorKey = key;
            emit CuratorReplaced(vault, curator, key);
        }
        emit ChangeExecuted(id, vault, c.kind);
    }

    /// @notice Sentinel veto of any queued change.
    function vetoMandate(uint256 id) external {
        Change storage c = _changes[id];
        if (c.status != ChangeStatus.QUEUED) revert NotQueued();
        if (msg.sender != vaultInfo[c.vault].sentinel) revert NotSentinel();
        c.status = ChangeStatus.VETOED;
        emit ChangeVetoed(id, c.vault, msg.sender);
    }

    /// @notice The proposer may withdraw a queued change.
    function cancelChange(uint256 id) external {
        Change storage c = _changes[id];
        if (c.status != ChangeStatus.QUEUED) revert NotQueued();
        if (msg.sender != c.proposer) revert NotCurator();
        c.status = ChangeStatus.CANCELLED;
        emit ChangeCancelled(id, c.vault);
    }

    // ------------------------------------------------------------------ keys and curators (PRD §12)

    /// @notice Rotate the curator signing key (EOA or ERC-1271). Timelocked.
    function setCuratorKey(address vault, address key) external returns (uint256 id) {
        VaultInfo memory info = _info(vault);
        if (msg.sender != info.curator) revert NotCurator();
        if (key == address(0)) revert ZeroAddress();
        id = _queue(vault, ChangeKind.CURATOR_KEY, uint64(block.timestamp) + _mandates[vault].timelock, abi.encode(key));
    }

    /// @notice Sentinel proposes a replacement curator (e.g. after slashing). Timelocked; depositors may exit.
    function proposeCuratorReplacement(address vault, address curator, address key) external returns (uint256 id) {
        VaultInfo memory info = _info(vault);
        if (msg.sender != info.sentinel) revert NotSentinel();
        if (curator == address(0) || key == address(0)) revert ZeroAddress();
        id = _queue(
            vault,
            ChangeKind.CURATOR_REPLACEMENT,
            uint64(block.timestamp) + _mandates[vault].timelock,
            abi.encode(curator, key)
        );
    }

    // ------------------------------------------------------------------ internal

    function _info(address vault) internal view returns (VaultInfo memory info) {
        info = vaultInfo[vault];
        if (!info.registered) revert NotRegistered();
    }

    function _queue(address vault, ChangeKind kind, uint64 eta, bytes memory data) internal returns (uint256 id) {
        id = _changes.length;
        _changes.push(Change(vault, kind, ChangeStatus.QUEUED, eta, msg.sender, data));
        emit ChangeQueued(id, vault, kind, eta, data);
    }

    /// @dev Fees are settled at the old rate before a fee change lands (PRD §7.7). A fee increase cannot
    /// apply without a successful settlement, so a curator cannot time it to an oracle outage.
    function _applyMandate(address vault, Mandate memory prev, Mandate memory next, bool immediate) internal {
        if (next.performanceFeeBps != prev.performanceFeeBps) {
            bool settled = IVaultMandateHooks(vault).settleFeesForMandateChange();
            if (!settled && next.performanceFeeBps > prev.performanceFeeBps) revert FeeSettlementRequired();
        }
        _mandates[vault] = next;
        emit MandateApplied(vault, MandateLib.hash(next), immediate, next);
    }
}
