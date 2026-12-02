export const TrackRecordImporterAbi = [
  {
    "type": "constructor",
    "inputs": [
      {
        "name": "owner_",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "brevisRequest_",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "passport_",
        "type": "address",
        "internalType": "contract IPassportImport"
      }
    ],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "acceptOwnership",
    "inputs": [],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "allowedVk",
    "inputs": [
      {
        "name": "",
        "type": "bytes32",
        "internalType": "bytes32"
      }
    ],
    "outputs": [
      {
        "name": "",
        "type": "bool",
        "internalType": "bool"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "applyBrevisOpResult",
    "inputs": [
      {
        "name": "_proofId",
        "type": "bytes32",
        "internalType": "bytes32"
      },
      {
        "name": "_nonce",
        "type": "uint64",
        "internalType": "uint64"
      },
      {
        "name": "_appVkHash",
        "type": "bytes32",
        "internalType": "bytes32"
      },
      {
        "name": "_appCommitHash",
        "type": "bytes32",
        "internalType": "bytes32"
      },
      {
        "name": "_appCircuitOutput",
        "type": "bytes",
        "internalType": "bytes"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "applyBrevisOpResults",
    "inputs": [
      {
        "name": "_proofIds",
        "type": "bytes32[]",
        "internalType": "bytes32[]"
      },
      {
        "name": "_nonces",
        "type": "uint64[]",
        "internalType": "uint64[]"
      },
      {
        "name": "_appVkHashes",
        "type": "bytes32[]",
        "internalType": "bytes32[]"
      },
      {
        "name": "_appCommitHashes",
        "type": "bytes32[]",
        "internalType": "bytes32[]"
      },
      {
        "name": "_appCircuitOutputs",
        "type": "bytes[]",
        "internalType": "bytes[]"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "brevisBatchCallback",
    "inputs": [
      {
        "name": "_appVkHashes",
        "type": "bytes32[]",
        "internalType": "bytes32[]"
      },
      {
        "name": "_appCircuitOutputs",
        "type": "bytes[]",
        "internalType": "bytes[]"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "brevisCallback",
    "inputs": [
      {
        "name": "_appVkHash",
        "type": "bytes32",
        "internalType": "bytes32"
      },
      {
        "name": "_appCircuitOutput",
        "type": "bytes",
        "internalType": "bytes"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "brevisOpConfig",
    "inputs": [],
    "outputs": [
      {
        "name": "challengeWindow",
        "type": "uint64",
        "internalType": "uint64"
      },
      {
        "name": "sigOption",
        "type": "uint8",
        "internalType": "uint8"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "brevisRequest",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "address"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "decodeOutput",
    "inputs": [
      {
        "name": "o",
        "type": "bytes",
        "internalType": "bytes"
      }
    ],
    "outputs": [
      {
        "name": "curator",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "fromBlock",
        "type": "uint64",
        "internalType": "uint64"
      },
      {
        "name": "toBlock",
        "type": "uint64",
        "internalType": "uint64"
      },
      {
        "name": "epochs",
        "type": "uint32",
        "internalType": "uint32"
      },
      {
        "name": "avgAlphaBps",
        "type": "int64",
        "internalType": "int64"
      },
      {
        "name": "maxDd",
        "type": "uint16",
        "internalType": "uint16"
      },
      {
        "name": "tvl",
        "type": "uint128",
        "internalType": "uint128"
      }
    ],
    "stateMutability": "pure"
  },
  {
    "type": "function",
    "name": "importedUpTo",
    "inputs": [
      {
        "name": "curator",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [
      {
        "name": "",
        "type": "uint64",
        "internalType": "uint64"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "owner",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "address"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "passport",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract IPassportImport"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "pendingOwner",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "address"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "renounceOwnership",
    "inputs": [],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "setVk",
    "inputs": [
      {
        "name": "vkHash",
        "type": "bytes32",
        "internalType": "bytes32"
      },
      {
        "name": "allowed",
        "type": "bool",
        "internalType": "bool"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "transferOwnership",
    "inputs": [
      {
        "name": "newOwner",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "event",
    "name": "Imported",
    "inputs": [
      {
        "name": "curator",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "fromBlock",
        "type": "uint64",
        "indexed": false,
        "internalType": "uint64"
      },
      {
        "name": "toBlock",
        "type": "uint64",
        "indexed": false,
        "internalType": "uint64"
      },
      {
        "name": "epochs",
        "type": "uint32",
        "indexed": false,
        "internalType": "uint32"
      },
      {
        "name": "avgAlphaBps",
        "type": "int64",
        "indexed": false,
        "internalType": "int64"
      },
      {
        "name": "uid",
        "type": "bytes32",
        "indexed": false,
        "internalType": "bytes32"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "OwnershipTransferStarted",
    "inputs": [
      {
        "name": "previousOwner",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "newOwner",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "OwnershipTransferred",
    "inputs": [
      {
        "name": "previousOwner",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "newOwner",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "VkSet",
    "inputs": [
      {
        "name": "vkHash",
        "type": "bytes32",
        "indexed": true,
        "internalType": "bytes32"
      },
      {
        "name": "allowed",
        "type": "bool",
        "indexed": false,
        "internalType": "bool"
      }
    ],
    "anonymous": false
  },
  {
    "type": "error",
    "name": "OverlappingImport",
    "inputs": [
      {
        "name": "fromBlock",
        "type": "uint64",
        "internalType": "uint64"
      },
      {
        "name": "importedUpTo",
        "type": "uint64",
        "internalType": "uint64"
      }
    ]
  },
  {
    "type": "error",
    "name": "OwnableInvalidOwner",
    "inputs": [
      {
        "name": "owner",
        "type": "address",
        "internalType": "address"
      }
    ]
  },
  {
    "type": "error",
    "name": "OwnableUnauthorizedAccount",
    "inputs": [
      {
        "name": "account",
        "type": "address",
        "internalType": "address"
      }
    ]
  },
  {
    "type": "error",
    "name": "VkNotAllowed",
    "inputs": [
      {
        "name": "vkHash",
        "type": "bytes32",
        "internalType": "bytes32"
      }
    ]
  }
] as const;
