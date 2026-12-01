// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {IShareClassModule} from "../interfaces/IQorvex.sol";
import {ClassToken, IClassTokenGate} from "./ClassToken.sol";
import {CoinbaseVerifiedGate} from "./CoinbaseVerifiedGate.sol";

interface ITrancheVault {
    function epoch() external view returns (uint64);
    function epochStartAlpha() external view returns (uint256);
}

/// @title TrancheManager
/// @notice Senior / junior tranches and the verified senior class over one Qorvex vault (PRD §4 share classes,
/// release 3). Each class is an ERC-20 backed by Standard vault shares held here.
///
/// Every epoch (after the vault's checkpoint) `roll()` reads how the vault did against HODL (ratio of the alpha
/// index E between checkpoints) and moves Standard shares between the pools:
///  - underperformance: the junior pool covers the seniors' shortfall vs HODL, up to `maxCoverBps` per epoch
///    and up to the junior pool's size (junior absorbs the first X% of underperformance);
///  - outperformance: seniors keep `10_000 - juniorAlphaShareBps` of their alpha; the rest is paid to junior
///    (junior receives a larger share of alpha).
/// Market beta is untouched: E already cancels it, so tranches only redistribute alpha.
contract TrancheManager is IShareClassModule, IClassTokenGate {
    using SafeERC20 for IERC20;

    uint8 public constant SENIOR = 1;
    uint8 public constant JUNIOR = 2;
    uint8 public constant VERIFIED_SENIOR = 3;
    uint256 internal constant ONE = 1e18;
    uint256 internal constant BPS = 10_000;

    address public immutable vault;
    uint16 public immutable juniorAlphaShareBps;
    uint16 public immutable maxCoverBps;
    CoinbaseVerifiedGate public immutable verifiedGate; // zero disables the verified class

    ClassToken public immutable seniorToken;
    ClassToken public immutable juniorToken;
    ClassToken public immutable verifiedToken;

    mapping(uint8 => uint256) public pool; // Standard shares backing each class
    uint256 public lastAlpha;
    uint64 public lastEpoch;

    event Rolled(uint64 indexed epoch, uint256 alphaRatio, int256 seniorTransfer, uint256 seniorPool, uint256 juniorPool);
    event ClassMinted(uint8 indexed class_, address indexed receiver, uint256 shares, uint256 tokens);
    event ClassBurned(uint8 indexed class_, address indexed owner, uint256 tokens, uint256 shares);

    error OnlyVault();
    error UnknownClass();
    error NotVerified(address account);

    constructor(address _vault, uint16 _juniorAlphaShareBps, uint16 _maxCoverBps, CoinbaseVerifiedGate _gate) {
        vault = _vault;
        juniorAlphaShareBps = _juniorAlphaShareBps;
        maxCoverBps = _maxCoverBps;
        verifiedGate = _gate;
        seniorToken = new ClassToken("Qorvex Senior", "qSNR", address(this), IClassTokenGate(address(0)));
        juniorToken = new ClassToken("Qorvex Junior", "qJNR", address(this), IClassTokenGate(address(0)));
        verifiedToken = new ClassToken("Qorvex Verified Senior", "qVSNR", address(this), IClassTokenGate(address(this)));
        lastEpoch = ITrancheVault(_vault).epoch();
        lastAlpha = ITrancheVault(_vault).epochStartAlpha();
    }

    function tokenOf(uint8 c) public view returns (ClassToken) {
        if (c == SENIOR) return seniorToken;
        if (c == JUNIOR) return juniorToken;
        if (c == VERIFIED_SENIOR) return verifiedToken;
        revert UnknownClass();
    }

    function canHold(address account) external view returns (bool) {
        return address(verifiedGate) != address(0) && verifiedGate.isVerified(account);
    }

    /// @notice Standard shares one class token is worth right now (1e18 scale), after a pending roll.
    function sharesPerToken(uint8 c) external view returns (uint256) {
        uint256 supply = tokenOf(c).totalSupply();
        return supply == 0 ? ONE : FullMath.mulDiv(pool[c], ONE, supply);
    }

    // ------------------------------------------------------------------ vault callbacks

    function onClassDeposit(uint8 c, address receiver, uint256 shares, address) external {
        if (msg.sender != vault) revert OnlyVault();
        if (c == VERIFIED_SENIOR && (address(verifiedGate) == address(0) || !verifiedGate.isVerified(receiver))) {
            revert NotVerified(receiver);
        }
        _roll();
        ClassToken t = tokenOf(c);
        uint256 supply = t.totalSupply();
        uint256 tokens = supply == 0 || pool[c] == 0 ? shares : FullMath.mulDiv(shares, supply, pool[c]);
        pool[c] += shares;
        t.mint(receiver, tokens);
        emit ClassMinted(c, receiver, shares, tokens);
    }

    function onClassWithdraw(uint8 c, address owner_, uint256 tokens) external returns (uint256 shares) {
        if (msg.sender != vault) revert OnlyVault();
        _roll();
        ClassToken t = tokenOf(c);
        shares = FullMath.mulDiv(tokens, pool[c], t.totalSupply()); // rounds down, in the pool's favour
        t.burn(owner_, tokens);
        pool[c] -= shares;
        IERC20(vault).safeTransfer(vault, shares);
        emit ClassBurned(c, owner_, tokens, shares);
    }

    // ------------------------------------------------------------------ epoch roll

    /// @notice Redistribute alpha between tranches for every vault epoch closed since the last roll.
    function roll() external {
        _roll();
    }

    function _roll() internal {
        uint64 ep = ITrancheVault(vault).epoch();
        if (ep == lastEpoch) return;
        uint256 a = ITrancheVault(vault).epochStartAlpha();
        uint256 prev = lastAlpha;
        lastEpoch = ep;
        lastAlpha = a;
        if (prev == 0 || a == prev) {
            emit Rolled(ep, ONE, 0, pool[SENIOR] + pool[VERIFIED_SENIOR], pool[JUNIOR]);
            return;
        }
        uint256 r = FullMath.mulDiv(a, ONE, prev); // E ratio over the period
        uint256 seniorTotal = pool[SENIOR] + pool[VERIFIED_SENIOR];
        int256 moved;
        if (seniorTotal == 0) {
            emit Rolled(ep, r, 0, 0, pool[JUNIOR]);
            return;
        }
        if (r < ONE) {
            // Junior tops seniors up so they sit at (r + covered) instead of r.
            uint256 loss = ONE - r;
            uint256 cap = uint256(maxCoverBps) * 1e14;
            uint256 covered = loss < cap ? loss : cap;
            uint256 topUp = FullMath.mulDiv(seniorTotal, covered, r);
            if (topUp > pool[JUNIOR]) topUp = pool[JUNIOR];
            pool[JUNIOR] -= topUp;
            _creditSeniors(topUp, seniorTotal, true);
            moved = int256(topUp);
        } else {
            // Seniors keep (1 - juniorShare) of their alpha; the rest goes to junior.
            uint256 gain = r - ONE;
            uint256 kept = ONE + FullMath.mulDiv(gain, BPS - juniorAlphaShareBps, BPS);
            uint256 target = FullMath.mulDiv(seniorTotal, kept, r);
            uint256 pay = seniorTotal - target;
            if (pool[JUNIOR] + pay > 0 && juniorToken.totalSupply() > 0) {
                _creditSeniors(pay, seniorTotal, false);
                pool[JUNIOR] += pay;
                moved = -int256(pay);
            }
        }
        emit Rolled(ep, r, moved, pool[SENIOR] + pool[VERIFIED_SENIOR], pool[JUNIOR]);
    }

    /// @dev Add (or remove) `amount` across the two senior pools pro rata.
    function _creditSeniors(uint256 amount, uint256 seniorTotal, bool add) internal {
        uint256 s = FullMath.mulDiv(amount, pool[SENIOR], seniorTotal);
        uint256 v = amount - s;
        if (add) {
            pool[SENIOR] += s;
            pool[VERIFIED_SENIOR] += v;
        } else {
            pool[SENIOR] -= s;
            pool[VERIFIED_SENIOR] -= v;
        }
    }
}
