// SPDX-License-Identifier: MIT
// Compiles Chainlink's Data Streams verifier (llo-feeds v0.3.0) so tests and local deployments use the real
// verification code with a local signer set standing in for the DON.
pragma solidity 0.8.19;

import {Verifier} from "@chainlink/llo/llo-feeds/v0.3.0/Verifier.sol";
import {VerifierProxy} from "@chainlink/llo/llo-feeds/v0.3.0/VerifierProxy.sol";
