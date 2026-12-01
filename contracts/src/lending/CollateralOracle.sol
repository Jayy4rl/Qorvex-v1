// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IOracle} from "@morpho-blue/interfaces/IOracle.sol";
import {IPriceGuard, IQorvexRegistry} from "../interfaces/IQorvex.sol";
import {Mandate} from "../libraries/Types.sol";
import {Valuation} from "../libraries/Valuation.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";

interface ICollateralVault {
    function poolKey() external view returns (PoolKey memory);
    function totalsAt(uint160 sqrtPriceX96) external view returns (uint256, uint256);
    function totalSupply() external view returns (uint256);
}

/// @title CollateralOracle
/// @notice Manipulation-resistant price of Qorvex vault shares for lending markets (PRD §5 release-4 modules,
/// §11 "Collateral and leverage"). Shares are valued from the vault's holdings at the PriceGuard reference price
/// (spaced TWAP checked against Chainlink), never at spot, then cut by a haircut. Donations cannot move it
/// (idle is tracked internally) and deposits are pro rata, so share price cannot be pumped in one transaction.
/// Without price consensus it falls back to the TWAP with a doubled haircut instead of reverting, so lending
/// markets can still liquidate.
///
/// Implements Morpho Blue's `IOracle.price()` and a Chainlink-style `latestRoundData()` for Euler-type markets.
contract CollateralOracle is IOracle {
    ICollateralVault public immutable vault;
    IPriceGuard public immutable guard;
    IQorvexRegistry public immutable registry;
    ProtocolConfig public immutable config;
    bool public immutable loanIsToken1;
    uint8 public immutable loanDecimals;
    uint16 public immutable haircutBps;

    error BadHaircut();

    constructor(
        ICollateralVault _vault,
        IPriceGuard _guard,
        IQorvexRegistry _registry,
        ProtocolConfig _config,
        address loanToken,
        uint16 _haircutBps
    ) {
        if (_haircutBps > 5000) revert BadHaircut();
        vault = _vault;
        guard = _guard;
        registry = _registry;
        config = _config;
        PoolKey memory k = _vault.poolKey();
        loanIsToken1 = loanToken == Currency.unwrap(k.currency1);
        require(loanIsToken1 || loanToken == Currency.unwrap(k.currency0), "loan token not in pair");
        loanDecimals = IERC20Metadata(loanToken).decimals();
        haircutBps = _haircutBps;
    }

    /// @notice Loan-token units one whole share (1e18) is worth, after the haircut; and whether prices agreed.
    function shareValue() public view returns (uint256 value, bool consensus) {
        uint256 supply = vault.totalSupply();
        if (supply == 0) return (0, false);
        PoolKey memory k = vault.poolKey();
        Mandate memory m = registry.mandateOf(address(vault));
        IPriceGuard.Consensus memory c = guard.consensus(k, m.priceToleranceBps, m.twapWindow);
        uint160 ref = c.refSqrtPriceX96;
        consensus = c.ok;
        if (!consensus) (,, ref) = guard.spotTwap(k, config.exitPriceToleranceBps(), m.twapWindow);
        (uint256 t0, uint256 t1) = vault.totalsAt(ref);
        uint256 v1 = Valuation.value(t0, t1, ref); // token1 units
        uint256 v = loanIsToken1 ? v1 : FullMath.mulDiv(FullMath.mulDiv(v1, Valuation.Q96, ref), Valuation.Q96, ref);
        uint256 cut = consensus ? haircutBps : 2 * uint256(haircutBps);
        value = FullMath.mulDiv(FullMath.mulDiv(v, 1e18, supply), 10_000 - cut, 10_000);
    }

    /// @inheritdoc IOracle
    /// @dev Morpho Blue: price of 1 collateral wei in loan wei, scaled by 1e36.
    function price() external view returns (uint256) {
        (uint256 v,) = shareValue();
        return v * 1e18;
    }

    function decimals() external view returns (uint8) {
        return loanDecimals;
    }

    /// @notice Chainlink-compatible view: answer = loan-token units per whole share.
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        (uint256 v,) = shareValue();
        return (1, int256(v), block.timestamp, block.timestamp, 1);
    }
}
