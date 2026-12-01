// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IEAS, AttestationRequest, AttestationRequestData} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";
import {ISchemaResolver} from "@eas/resolver/ISchemaResolver.sol";
import {IPassportAttester, IQorvexRegistry} from "./interfaces/IQorvex.sol";

/// @title PassportAttester
/// @notice Curator passports (PRD §4 "Passport", §7.4, §7.11): an Ethereum Attestation Service attestation
/// written at every epoch close, chained per curator (refUID), plus the on-chain record that drives
/// passport tiers. Tiers set a curator's capacity cap and gate Morpho allocations.
///
/// If EAS is unavailable the epoch record is still stored here and `backfill` attests it later
/// (PRD §9: "Ledger keeps the record on-chain; attestations backfill later").
contract PassportAttester is IPassportAttester, Ownable2Step {
    string public constant SCHEMA =
        "address vault,address curator,uint64 epoch,uint256 alphaIndex,int256 epochReturnBps,uint256 maxDrawdownBps,uint32 rebalanceCount,uint32 intentRejections,uint256 tvl";

    struct Tier {
        string name;
        uint32 minEpochs; // attested epochs
        int32 minAvgAlphaBps; // TVL-weighted mean epoch alpha return
        uint16 maxDrawdownBps; // current drawdown ceiling (a breach lowers the tier)
        uint128 cap; // capacity cap, 18-decimal quote units
    }

    struct Passport {
        uint32 epochs;
        int256 weightedAlphaSum; // sum(epochReturnBps * tvl)
        uint256 tvlSum;
        uint16 currentDrawdownBps; // worst current drawdown across the curator's vaults
        uint16 worstDrawdownBps; // all-time worst
        uint8 tier;
        bytes32 lastUid;
    }

    struct EpochRecord {
        address curator;
        EpochStats stats;
        bytes32 uid;
        bool exists;
    }

    IEAS public immutable eas;
    IQorvexRegistry public immutable registry;
    bytes32 public immutable schemaUID;
    address public factory;
    address private immutable _deployer;

    Tier[] internal _tiers;
    mapping(address curator => Passport) internal _passports;
    mapping(address curator => address[]) internal _curatorVaults;
    mapping(address vault => bool) public isVault;
    mapping(address vault => uint16) public vaultDrawdownBps;
    mapping(address vault => mapping(uint64 epoch => EpochRecord)) internal _records;

    // open passport standard + imported history (release 4)
    string public constant IMPORT_SCHEMA =
        "address curator,uint32 epochs,int256 avgAlphaBps,uint16 maxDrawdownBps,uint256 tvl,bytes32 proofRef";
    bytes32 public immutable importSchemaUID;
    mapping(address => bool) public isWriter;
    mapping(address subject => address writer) public externalSubject;
    address public importer;
    uint32 public maxImportedEpochs;
    mapping(address curator => uint32) public importedEpochs;

    event EpochAttested(
        address indexed vault, address indexed curator, uint64 indexed epoch, bytes32 uid, EpochStats stats
    );
    event AttestationDeferred(address indexed vault, uint64 indexed epoch);
    event TierChanged(address indexed curator, uint8 fromTier, uint8 toTier);
    event TiersUpdated(uint256 count);
    event WriterSet(address indexed writer, bool allowed);
    event ImporterSet(address indexed importer, uint32 maxImportedEpochs);
    event RecordImported(
        address indexed curator, uint32 epochs, int256 avgAlphaBps, uint16 maxDrawdownBps, bytes32 proofRef, bytes32 uid
    );

    error NotFactory();
    error NotVault();
    error AlreadySet();
    error InvalidTiers();
    error NothingToBackfill();
    error NotWriter();

    constructor(address governance, IEAS _eas, ISchemaRegistry schemaRegistry, IQorvexRegistry _registry, Tier[] memory tiers)
        Ownable(governance)
    {
        eas = _eas;
        registry = _registry;
        _deployer = msg.sender;
        schemaUID = schemaRegistry.register(SCHEMA, ISchemaResolver(address(0)), false);
        importSchemaUID = schemaRegistry.register(IMPORT_SCHEMA, ISchemaResolver(address(0)), false);
        _setTiers(tiers);
    }

    function setFactory(address f) external {
        if (msg.sender != _deployer || factory != address(0)) revert AlreadySet();
        factory = f;
    }

    /// @notice PRD §4 example tiers: New, Proven, Established. Caps are 18-decimal quote (USD) units.
    function defaultTiers() public pure returns (Tier[] memory t) {
        t = new Tier[](3);
        t[0] = Tier("New", 0, type(int32).min, 10_000, 250_000e18);
        t[1] = Tier("Proven", 30, 0, 1_000, 2_500_000e18);
        t[2] = Tier("Established", 90, 0, 1_500, 25_000_000e18);
    }

    // ------------------------------------------------------------------ governance

    /// @notice Passport tier thresholds (protocol timelock). Vault caps pick them up at their next checkpoint.
    function setTiers(Tier[] calldata tiers) external onlyOwner {
        _setTiers(tiers);
    }

    function _setTiers(Tier[] memory tiers) internal {
        if (tiers.length == 0 || tiers[0].minEpochs != 0) revert InvalidTiers();
        delete _tiers;
        for (uint256 i; i < tiers.length; i++) {
            if (i > 0 && tiers[i].minEpochs < tiers[i - 1].minEpochs) revert InvalidTiers();
            _tiers.push(tiers[i]);
        }
        emit TiersUpdated(tiers.length);
    }

    // ------------------------------------------------------------------ vault hooks

    function registerVault(address vault, address curator) external {
        if (msg.sender != factory) revert NotFactory();
        isVault[vault] = true;
        _curatorVaults[curator].push(vault);
    }

    /// @inheritdoc IPassportAttester
    function attestEpoch(address vault, uint64 epoch, EpochStats calldata stats) external returns (bytes32 uid) {
        if (msg.sender != vault || !isVault[vault]) revert NotVault();
        uid = _record(vault, registry.curatorOf(vault), epoch, stats);
    }

    // ------------------------------------------------------------------ open passport standard (release 4)

    /// @notice Another hook or vault system approved by governance writes its curators' epochs into the same
    /// passport schema, so one record follows a curator across protocols. `subject` is the writer's vault id.
    function attestExternal(address curator, address subject, uint64 epoch, EpochStats calldata stats)
        external
        returns (bytes32 uid)
    {
        if (!isWriter[msg.sender] || isVault[subject]) revert NotWriter();
        externalSubject[subject] = msg.sender;
        uid = _record(subject, curator, epoch, stats);
    }

    /// @notice Historical record proved off-chain (Brevis ZK proof of past Uniswap positions, release 4),
    /// submitted by the governance-approved importer. Imported epochs are capped by `maxImportedEpochs`.
    function importRecord(
        address curator,
        uint32 epochs,
        int256 avgAlphaBps,
        uint16 maxDrawdownBps,
        uint256 tvl,
        bytes32 proofRef
    ) external returns (bytes32 uid) {
        if (msg.sender != importer) revert NotWriter();
        Passport storage p = _passports[curator];
        uint32 room = importedEpochs[curator] >= maxImportedEpochs ? 0 : maxImportedEpochs - importedEpochs[curator];
        uint32 credited = epochs < room ? epochs : room;
        importedEpochs[curator] += credited;
        p.epochs += credited;
        p.weightedAlphaSum += avgAlphaBps * int256(tvl) * int256(uint256(credited));
        p.tvlSum += tvl * credited;
        if (maxDrawdownBps > p.worstDrawdownBps) p.worstDrawdownBps = maxDrawdownBps;
        bytes memory data = abi.encode(curator, epochs, avgAlphaBps, maxDrawdownBps, tvl, proofRef);
        try eas.attest(
            AttestationRequest({
                schema: importSchemaUID,
                data: AttestationRequestData({
                    recipient: curator,
                    expirationTime: 0,
                    revocable: false,
                    refUID: p.lastUid,
                    data: data,
                    value: 0
                })
            })
        ) returns (bytes32 u) {
            uid = u;
        } catch {}
        emit RecordImported(curator, credited, avgAlphaBps, maxDrawdownBps, proofRef, uid);
        uint8 next = _computeTier(p);
        if (next != p.tier) {
            emit TierChanged(curator, p.tier, next);
            p.tier = next;
        }
    }

    function setWriter(address writer, bool allowed) external onlyOwner {
        isWriter[writer] = allowed;
        emit WriterSet(writer, allowed);
    }

    function setImporter(address importer_, uint32 maxImported) external onlyOwner {
        importer = importer_;
        maxImportedEpochs = maxImported;
        emit ImporterSet(importer_, maxImported);
    }

    function _record(address vault, address curator, uint64 epoch, EpochStats calldata stats)
        internal
        returns (bytes32 uid)
    {
        if (!_isCuratorVault(curator, vault)) _curatorVaults[curator].push(vault);

        Passport storage p = _passports[curator];
        p.epochs += 1;
        p.weightedAlphaSum += stats.epochReturnBps * int256(stats.tvl);
        p.tvlSum += stats.tvl;
        uint16 dd = uint16(stats.maxDrawdownBps > 10_000 ? 10_000 : stats.maxDrawdownBps);
        vaultDrawdownBps[vault] = dd;
        p.currentDrawdownBps = _maxDrawdown(curator);
        if (dd > p.worstDrawdownBps) p.worstDrawdownBps = dd;

        _records[vault][epoch] = EpochRecord(curator, stats, bytes32(0), true);
        uid = _attest(vault, curator, epoch, stats, p.lastUid);
        if (uid != bytes32(0)) {
            p.lastUid = uid;
            _records[vault][epoch].uid = uid;
            emit EpochAttested(vault, curator, epoch, uid, stats);
        } else {
            emit AttestationDeferred(vault, epoch);
        }

        uint8 next = _computeTier(p);
        if (next != p.tier) {
            emit TierChanged(curator, p.tier, next);
            p.tier = next;
        }
    }

    /// @notice Attest an epoch whose EAS write failed. Callable by anyone.
    function backfill(address vault, uint64 epoch) external returns (bytes32 uid) {
        EpochRecord storage r = _records[vault][epoch];
        if (!r.exists || r.uid != bytes32(0)) revert NothingToBackfill();
        Passport storage p = _passports[r.curator];
        uid = _attest(vault, r.curator, epoch, r.stats, p.lastUid);
        if (uid == bytes32(0)) revert NothingToBackfill();
        r.uid = uid;
        p.lastUid = uid;
        emit EpochAttested(vault, r.curator, epoch, uid, r.stats);
    }

    function _attest(address vault, address curator, uint64 epoch, EpochStats memory s, bytes32 refUid)
        internal
        returns (bytes32 uid)
    {
        bytes memory data = abi.encode(
            vault,
            curator,
            epoch,
            s.alphaIndex,
            s.epochReturnBps,
            s.maxDrawdownBps,
            s.rebalanceCount,
            s.intentRejections,
            s.tvl
        );
        AttestationRequest memory req = AttestationRequest({
            schema: schemaUID,
            data: AttestationRequestData({
                recipient: curator,
                expirationTime: 0,
                revocable: false,
                refUID: refUid,
                data: data,
                value: 0
            })
        });
        try eas.attest(req) returns (bytes32 u) {
            uid = u;
        } catch {}
    }

    // ------------------------------------------------------------------ views

    /// @inheritdoc IPassportAttester
    function tierOf(address curator) external view returns (uint8) {
        return _passports[curator].tier;
    }

    /// @inheritdoc IPassportAttester
    function tierCap(uint8 tier) external view returns (uint256) {
        if (tier >= _tiers.length) tier = uint8(_tiers.length - 1);
        return _tiers[tier].cap;
    }

    function getTiers() external view returns (Tier[] memory) {
        return _tiers;
    }

    function passportOf(address curator) external view returns (Passport memory p, int256 avgAlphaBps) {
        p = _passports[curator];
        avgAlphaBps = p.tvlSum == 0 ? int256(0) : p.weightedAlphaSum / int256(p.tvlSum);
    }

    function curatorVaults(address curator) external view returns (address[] memory) {
        return _curatorVaults[curator];
    }

    function record(address vault, uint64 epoch) external view returns (EpochRecord memory) {
        return _records[vault][epoch];
    }

    // ------------------------------------------------------------------ internal

    function _computeTier(Passport storage p) internal view returns (uint8) {
        int256 avg = p.tvlSum == 0 ? int256(0) : p.weightedAlphaSum / int256(p.tvlSum);
        for (uint256 i = _tiers.length; i > 0; i--) {
            Tier storage t = _tiers[i - 1];
            if (p.epochs >= t.minEpochs && avg >= t.minAvgAlphaBps && p.currentDrawdownBps <= t.maxDrawdownBps) {
                return uint8(i - 1);
            }
        }
        return 0;
    }

    function _maxDrawdown(address curator) internal view returns (uint16 m) {
        address[] storage vs = _curatorVaults[curator];
        for (uint256 i; i < vs.length; i++) {
            uint16 d = vaultDrawdownBps[vs[i]];
            if (d > m) m = d;
        }
    }

    function _isCuratorVault(address curator, address vault) internal view returns (bool) {
        address[] storage vs = _curatorVaults[curator];
        for (uint256 i; i < vs.length; i++) {
            if (vs[i] == vault) return true;
        }
        return false;
    }
}
