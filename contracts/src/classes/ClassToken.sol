// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

interface IClassTokenGate {
    function canHold(address account) external view returns (bool);
}

/// @notice ERC-20 for one share class (release 3). Minted/burned by its class module; transfers can be gated
/// (the verified senior class only moves between Coinbase-verified wallets).
contract ClassToken is ERC20 {
    address public immutable module;
    IClassTokenGate public immutable gate;

    error OnlyModule();
    error NotEligible(address account);

    constructor(string memory name_, string memory symbol_, address module_, IClassTokenGate gate_) ERC20(name_, symbol_) {
        module = module_;
        gate = gate_;
    }

    function mint(address to, uint256 amount) external {
        if (msg.sender != module) revert OnlyModule();
        _mint(to, amount);
    }

    function burn(address from, uint256 amount) external {
        if (msg.sender != module) revert OnlyModule();
        _burn(from, amount);
    }

    function _update(address from, address to, uint256 value) internal override {
        if (address(gate) != address(0) && to != address(0) && to != module && !gate.canHold(to)) revert NotEligible(to);
        super._update(from, to, value);
    }
}
