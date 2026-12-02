export const ShareClassFactoryAbi = [
  {
    "type": "constructor",
    "inputs": [
      {
        "name": "_config",
        "type": "address",
        "internalType": "contract ProtocolConfig"
      },
      {
        "name": "_vaultFactory",
        "type": "address",
        "internalType": "contract IFactoryFlag"
      },
      {
        "name": "_guard",
        "type": "address",
        "internalType": "contract IPriceGuard"
      },
      {
        "name": "_registry",
        "type": "address",
        "internalType": "contract IQorvexRegistry"
      },
      {
        "name": "_gate",
        "type": "address",
        "internalType": "contract CoinbaseVerifiedGate"
      },
      {
        "name": "_panoptic",
        "type": "address",
        "internalType": "contract IPanopticPool"
      },
      {
        "name": "_sfpm",
        "type": "address",
        "internalType": "contract ISFPM"
      }
    ],
    "stateMutability": "nonpayable"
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
    "name": "createHedgeModule",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "marginBps",
        "type": "uint16",
        "internalType": "uint16"
      },
      {
        "name": "rehedgeBps",
        "type": "uint16",
        "internalType": "uint16"
      },
      {
        "name": "itmTicks",
        "type": "int24",
        "internalType": "int24"
      }
    ],
    "outputs": [
      {
        "name": "h",
        "type": "address",
        "internalType": "contract HedgeModule"
      }
    ],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "createTrancheManager",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "internalType": "address"
      },
      {
        "name": "juniorAlphaShareBps",
        "type": "uint16",
        "internalType": "uint16"
      },
      {
        "name": "maxCoverBps",
        "type": "uint16",
        "internalType": "uint16"
      }
    ],
    "outputs": [
      {
        "name": "m",
        "type": "address",
        "internalType": "contract TrancheManager"
      }
    ],
    "stateMutability": "nonpayable"
  },
  {
    "type": "function",
    "name": "guard",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract IPriceGuard"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "panoptic",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract IPanopticPool"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "registry",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract IQorvexRegistry"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "sfpm",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract ISFPM"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "vaultFactory",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract IFactoryFlag"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "function",
    "name": "verifiedGate",
    "inputs": [],
    "outputs": [
      {
        "name": "",
        "type": "address",
        "internalType": "contract CoinbaseVerifiedGate"
      }
    ],
    "stateMutability": "view"
  },
  {
    "type": "event",
    "name": "HedgeModuleCreated",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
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
    "name": "TrancheManagerCreated",
    "inputs": [
      {
        "name": "vault",
        "type": "address",
        "indexed": true,
        "internalType": "address"
      },
      {
        "name": "manager",
        "type": "address",
        "indexed": false,
        "internalType": "address"
      },
      {
        "name": "juniorAlphaShareBps",
        "type": "uint16",
        "indexed": false,
        "internalType": "uint16"
      },
      {
        "name": "maxCoverBps",
        "type": "uint16",
        "indexed": false,
        "internalType": "uint16"
      }
    ],
    "anonymous": false
  },
  {
    "type": "error",
    "name": "BadParams",
    "inputs": []
  },
  {
    "type": "error",
    "name": "HedgingUnavailable",
    "inputs": []
  },
  {
    "type": "error",
    "name": "NotVault",
    "inputs": []
  }
] as const;
