export const QorvexRegistryAbi = [
  {
    "type": "constructor",
    "inputs": [
      {
        "name": "_config",
        "type": "address",
        "internalType": "contract ProtocolConfig"
      }
    ],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "cancelChange",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "changeCount",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "classModuleOf",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "class_",
        "type": "uint8",
        "internalType": "uint8"
      }
    ],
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
    "name": "config",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract ProtocolConfig"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "curatorKeyOf",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      }
    ],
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
    "name": "curatorOf",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      }
    ],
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
    "name": "executeMandate",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "factory",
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
    "name": "getChange",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "outputs": [
      {
        "name": "",
        "type": "tuple",
        "internalType": "struct QorvexRegistry.Change",
        "components": [
          {
            "name": "vault",
            "type": "address",
            "internalType": "address"
          },
          {
            "name": "kind",
            "type": "uint8",
            "internalType": "enum QorvexRegistry.ChangeKind"
          },
          {
            "name": "status",
            "type": "uint8",
            "internalType": "enum QorvexRegistry.ChangeStatus"
          },
          {
            "name": "eta",
            "type": "uint64",
            "internalType": "uint64"
          },
          {
            "name": "proposer",
            "type": "address",
            "internalType": "address"
          },
          {
            "name": "data",
            "type": "bytes",
            "internalType": "bytes"
          }
        ]
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "mandateOf",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [
      {
        "name": "",
        "type": "tuple",
        "internalType": "struct Mandate",
        "components": [
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxCenterOffsetBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxRebalancesPerEpoch",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMoveBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMovePerEpochBps",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxSwapBpsOfDepth",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "priceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "twapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "costAllowanceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxTvl",
            "type": "uint128",
            "internalType": "uint128"
          },
          {
            "name": "impactThresholdBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "typicalSwapBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "safeWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "deadmanEpochs",
            "type": "uint8",
            "internalType": "uint8"
          },
          {
            "name": "maxDrawdownBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "performanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "epochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "timelock",
            "type": "uint32",
            "internalType": "uint32"
          }
        ]
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "pendingMandate",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "outputs": [
      {
        "name": "m",
        "type": "tuple",
        "internalType": "struct Mandate",
        "components": [
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxCenterOffsetBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxRebalancesPerEpoch",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMoveBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMovePerEpochBps",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxSwapBpsOfDepth",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "priceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "twapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "costAllowanceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxTvl",
            "type": "uint128",
            "internalType": "uint128"
          },
          {
            "name": "impactThresholdBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "typicalSwapBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "safeWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "deadmanEpochs",
            "type": "uint8",
            "internalType": "uint8"
          },
          {
            "name": "maxDrawdownBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "performanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "epochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "timelock",
            "type": "uint32",
            "internalType": "uint32"
          }
        ]
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "proposeCuratorReplacement",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "curator",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "key",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "proposeMandate",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "m",
        "type": "tuple",
        "internalType": "struct Mandate",
        "components": [
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxCenterOffsetBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxRebalancesPerEpoch",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMoveBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMovePerEpochBps",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxSwapBpsOfDepth",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "priceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "twapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "costAllowanceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxTvl",
            "type": "uint128",
            "internalType": "uint128"
          },
          {
            "name": "impactThresholdBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "typicalSwapBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "safeWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "deadmanEpochs",
            "type": "uint8",
            "internalType": "uint8"
          },
          {
            "name": "maxDrawdownBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "performanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "epochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "timelock",
            "type": "uint32",
            "internalType": "uint32"
          }
        ]
      }
    ],
    "outputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "registerVault",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "curator",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "curatorKey",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "sentinel",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "m",
        "type": "tuple",
        "internalType": "struct Mandate",
        "components": [
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxCenterOffsetBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxRebalancesPerEpoch",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMoveBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMovePerEpochBps",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxSwapBpsOfDepth",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "priceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "twapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "costAllowanceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxTvl",
            "type": "uint128",
            "internalType": "uint128"
          },
          {
            "name": "impactThresholdBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "typicalSwapBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "safeWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "deadmanEpochs",
            "type": "uint8",
            "internalType": "uint8"
          },
          {
            "name": "maxDrawdownBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "performanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "epochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "timelock",
            "type": "uint32",
            "internalType": "uint32"
          }
        ]
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "sentinelOf",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      }
    ],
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
    "name": "setClassModule",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "class_",
        "type": "uint8",
        "internalType": "uint8"
      },
      {
        "name": "module",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "setCuratorKey",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "key",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "setFactory",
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
    "name": "setVoting",
    "inputs": [
      {
        "name": "v",
        "type": "address",
        "internalType": "contract IMandateVoting"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "vaultInfo",
    "inputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "address"
      }
    ],
    "outputs": [
      {
        "name": "curator",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "curatorKey",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "sentinel",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "registered",
        "type": "bool",
        "internalType": "bool"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "vetoMandate",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "internalType": "uint256"
      }
    ],
    "outputs": [],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "voting",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract IMandateVoting"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "event",
    "name": "ChangeBlockedByDepositors",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "indexed": true,
        "internalType": "uint256"
      },
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "ChangeCancelled",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "indexed": true,
        "internalType": "uint256"
      },
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "ChangeExecuted",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "indexed": true,
        "internalType": "uint256"
      },
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "kind",
        "type": "uint8",
        "indexed": false,
        "internalType": "enum QorvexRegistry.ChangeKind"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "ChangeQueued",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "indexed": true,
        "internalType": "uint256"
      },
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "kind",
        "type": "uint8",
        "indexed": false,
        "internalType": "enum QorvexRegistry.ChangeKind"
      },
      {
        "name": "eta",
        "type": "uint64",
        "indexed": false,
        "internalType": "uint64"
      },
      {
        "name": "data",
        "type": "bytes",
        "indexed": false,
        "internalType": "bytes"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "ChangeVetoed",
    "inputs": [
      {
        "name": "id",
        "type": "uint256",
        "indexed": true,
        "internalType": "uint256"
      },
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "sentinel",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "ClassModuleSet",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "class_",
        "type": "uint8",
        "indexed": true,
        "internalType": "uint8"
      },
      {
        "name": "module",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "CuratorKeyUpdated",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "key",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "CuratorReplaced",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "curator",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      },
      {
        "name": "key",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "MandateApplied",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "mandateHash",
        "type": "bytes32",
        "indexed": false,
        "internalType": "bytes32"
      },
      {
        "name": "immediate",
        "type": "bool",
        "indexed": false,
        "internalType": "bool"
      },
      {
        "name": "mandate",
        "type": "tuple",
        "indexed": false,
        "internalType": "struct Mandate",
        "components": [
          {
            "name": "minWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "maxCenterOffsetBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minRebalanceInterval",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxRebalancesPerEpoch",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMoveBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxMovePerEpochBps",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "maxSwapBpsOfDepth",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "priceToleranceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "twapWindow",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "costAllowanceBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "maxTvl",
            "type": "uint128",
            "internalType": "uint128"
          },
          {
            "name": "impactThresholdBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "typicalSwapBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "safeWidthTicks",
            "type": "uint24",
            "internalType": "uint24"
          },
          {
            "name": "deadmanEpochs",
            "type": "uint8",
            "internalType": "uint8"
          },
          {
            "name": "maxDrawdownBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "minBondBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "performanceFeeBps",
            "type": "uint16",
            "internalType": "uint16"
          },
          {
            "name": "epochLength",
            "type": "uint32",
            "internalType": "uint32"
          },
          {
            "name": "timelock",
            "type": "uint32",
            "internalType": "uint32"
          }
        ]
      }
    ],
    "anonymous": false
  },
  {
    "type": "event",
    "name": "VaultRegistered",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "curator",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "curatorKey",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      },
      {
        "name": "sentinel",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      }
    ],
    "anonymous": false
  },
  {
    "type": "error",
    "name": "AlreadySet",
    "inputs": []
  },
  {
    "type": "error",
    "name": "FeeSettlementRequired",
    "inputs": []
  },
  {
    "type": "error",
    "name": "MandateOutOfBounds",
    "inputs": [
      {
        "name": "field",
        "type": "uint8",
        "internalType": "uint8"
      }
    ]
  },
  {
    "type": "error",
    "name": "NotClassModule",
    "inputs": []
  },
  {
    "type": "error",
    "name": "NotCurator",
    "inputs": []
  },
  {
    "type": "error",
    "name": "NotFactory",
    "inputs": []
  },
  {
    "type": "error",
    "name": "NotQueued",
    "inputs": []
  },
  {
    "type": "error",
    "name": "NotRegistered",
    "inputs": []
  },
  {
    "type": "error",
    "name": "NotSentinel",
    "inputs": []
  },
  {
    "type": "error",
    "name": "SentinelMayOnlyReduceRisk",
    "inputs": []
  },
  {
    "type": "error",
    "name": "TimelockActive",
    "inputs": [
      {
        "name": "eta",
        "type": "uint64",
        "internalType": "uint64"
      }
    ]
  },
  {
    "type": "error",
    "name": "ZeroAddress",
    "inputs": []
  }
] as const;
