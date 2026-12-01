// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {RebalanceIntent} from "../libraries/Types.sol";

/// @title IntentBoard
/// @notice On-chain bulletin for signed intents (PRD §5 "Intent relay", §9 Reactive Network).
/// Posting emits an event Reactive contracts subscribe to, so due intents get submitted without a keeper.
/// The board holds no authority: anyone may post, nobody can alter an intent (the signature would break),
/// and the vault re-verifies everything on execution.
contract IntentBoard {
    event IntentPosted(
        address indexed vault, uint256 indexed nonce, uint64 validAfter, uint64 validUntil, RebalanceIntent intent, bytes signature
    );

    function postIntent(RebalanceIntent calldata intent, bytes calldata signature) external {
        emit IntentPosted(intent.vault, intent.nonce, intent.validAfter, intent.validUntil, intent, signature);
    }
}
