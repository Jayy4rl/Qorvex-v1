export const ProtocolConfigAbi = [
  {
    "type": "constructor",
    "inputs": [
      {
        "name": "governance",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "_treasury",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "b",
        "type": "tuple",
        "internalType": "struct ProtocolBounds",
        "components": [
          {
            "name": "maxPerformanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "protocolFeeShareBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minTimelock",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxFreeze",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "exitPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          }
        ]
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
    "name": "allowClassModule",
    "inputs": [
      {
        "name": "module",
        "type": "address",
        "internalType": "address"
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
    "name": "bounds",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "tuple",
        "internalType": "struct ProtocolBounds",
        "components": [
          {
            "name": "maxPerformanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "protocolFeeShareBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minTimelock",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxFreeze",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "exitPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          }
        ]
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "classModuleFactory",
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
    "name": "defaultBounds",
    "inputs": [],
    "outputs": [
      {
        "name": "b",
        "type": "tuple",
        "internalType": "struct ProtocolBounds",
        "components": [
          {
            "name": "maxPerformanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "protocolFeeShareBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minTimelock",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxFreeze",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "exitPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          }
        ]
      }
    ],
    "stateMutability": "pure"
  },
  {
    "type": "function",
    "name": "exitPriceToleranceBps",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "uint16",
        "internalType": "uint16"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "hasSwapVenue",
    "inputs": [
      {
        "name": "",
        "type": "bytes32",
        "internalType": "PoolId"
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
    "name": "isClassModule",
    "inputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "address"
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
    "name": "isFiller",
    "inputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "address"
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
    "name": "maxFreeze",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "uint32",
        "internalType": "uint32"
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
    "name": "protocolFeeShareBps",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "uint16",
        "internalType": "uint16"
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
    "name": "setBounds",
    "inputs": [
      {
        "name": "b",
        "type": "tuple",
        "internalType": "struct ProtocolBounds",
        "components": [
          {
            "name": "maxPerformanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "protocolFeeShareBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minTimelock",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxFreeze",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "exitPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          }
        ]
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "setClassModuleFactory",
    "inputs": [
      {
        "name": "f",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "setFiller",
    "inputs": [
      {
        "name": "filler",
        "type": "address",
        "internalType": "address"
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
    "name": "setSwapVenue",
    "inputs": [
      {
        "name": "qorvexPool",
        "type": "tuple",
        "internalType": "struct PoolKey",
        "components": [
          {
            "name": "currency0",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "currency1",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "fee",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "tickSpacing",
            "type": "int24",
            "internalType": "int24"
          },
          {
            "name": "hooks",
            "type": "address",
            "internalType": "contract IHooks"
          }
        ]
      },
      {
        "name": "venue",
        "type": "tuple",
        "internalType": "struct PoolKey",
        "components": [
          {
            "name": "currency0",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "currency1",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "fee",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "tickSpacing",
            "type": "int24",
            "internalType": "int24"
          },
          {
            "name": "hooks",
            "type": "address",
            "internalType": "contract IHooks"
          }
        ]
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "setTreasury",
    "inputs": [
      {
        "name": "t",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "swapVenue",
    "inputs": [
      {
        "name": "qorvexPool",
        "type": "tuple",
        "internalType": "struct PoolKey",
        "components": [
          {
            "name": "currency0",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "currency1",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "fee",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "tickSpacing",
            "type": "int24",
            "internalType": "int24"
          },
          {
            "name": "hooks",
            "type": "address",
            "internalType": "contract IHooks"
          }
        ]
      }
    ],
    "outputs": [
      {
        "name": "",
        "type": "tuple",
        "internalType": "struct PoolKey",
        "components": [
          {
            "name": "currency0",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "currency1",
            "type": "address",
            "internalType": "Currency"
          },
          {
            "name": "fee",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "tickSpacing",
            "type": "int24",
            "internalType": "int24"
          },
          {
            "name": "hooks",
            "type": "address",
            "internalType": "contract IHooks"
          }
        ]
      }
    ],
    "stateMutability": "view"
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
    "type": "function",
    "name": "treasury",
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
    "type": "event",
    "name": "BoundsUpdated",
    "inputs": [
      {
        "name": "bounds",
        "type": "tuple",
        "indexed": false,
        "internalType": "struct ProtocolBounds",
        "components": [
          {
            "name": "maxPerformanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "protocolFeeShareBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minTimelock",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxFreeze",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxEpochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxTwapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "exitPriceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          }
        ]
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "ClassModuleAllowed",
    "inputs": [
      {
        "name": "module",
        "type": "address",
        "indexed": true,
        "internalType": "address"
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
    "type": "event",
    "name": "ClassModuleFactorySet",
    "inputs": [
      {
        "name": "factory",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "FillerSet",
    "inputs": [
      {
        "name": "filler",
        "type": "address",
        "indexed": true,
        "internalType": "address"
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
    "name": "SwapVenueSet",
    "inputs": [
      {
        "name": "qorvexPool",
        "type": "bytes32",
        "indexed": true,
        "internalType": "PoolId"
      },
      {
        "name": "venue",
        "type": "bytes32",
        "indexed": true,
        "internalType": "PoolId"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "TreasuryUpdated",
    "inputs": [
      {
        "name": "treasury",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "error",
    "name": "InvalidBounds",
    "inputs": []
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
    "name": "VenueMismatch",
    "inputs": []
  }
] as const;
