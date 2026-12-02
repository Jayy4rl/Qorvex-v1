// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";

/// @notice Deploys committed third-party artifacts (contracts/test/fixtures) on a public chain. The fixtures were
/// linked against fixed placeholder library addresses (scripts/build-external-fixtures.sh); here each placeholder is
/// replaced by the library's real deployed address before deployment, so no code is placed at fixed addresses.
abstract contract LinkedDeploy is Script {
    struct Links {
        address[] from;
        address[] to;
    }

    function _noLinks() internal pure returns (Links memory l) {
        l.from = new address[](0);
        l.to = new address[](0);
    }

    function _relink(bytes memory code, Links memory l) internal pure returns (bytes memory) {
        for (uint256 k; k < l.from.length; ++k) {
            bytes20 a = bytes20(l.from[k]);
            bytes20 b = bytes20(l.to[k]);
            if (code.length < 20) break;
            for (uint256 i; i + 20 <= code.length; ++i) {
                bytes20 w;
                assembly {
                    w := mload(add(add(code, 0x20), i))
                }
                if (w == a) {
                    for (uint256 j; j < 20; ++j) {
                        code[i + j] = b[j];
                    }
                    i += 19;
                }
            }
        }
        return code;
    }

    /// @dev CREATE from the broadcasting account (recorded as a deployment transaction).
    function _deployArtifact(string memory artifact, bytes memory args, Links memory l) internal returns (address a) {
        bytes memory init = bytes.concat(_relink(vm.getCode(artifact), l), args);
        assembly {
            a := create(0, add(init, 0x20), mload(init))
        }
        require(a != address(0), string.concat("deploy failed: ", artifact));
    }
}
