# Chainlink Data Streams verifier (vendored subset)

Files copied verbatim from [smartcontractkit/chainlink-evm](https://github.com/smartcontractkit/chainlink-evm)
(`contracts/src/v0.8/llo-feeds/{v0.3.0,libraries}` and `contracts/src/v0.8/shared/{access,interfaces}`) at the
commit in `COMMIT`. All files carry `SPDX-License-Identifier: MIT`.

Qorvex uses them only to deploy Chainlink's real `Verifier` + `VerifierProxy` on local chains and in tests, with a
local oracle set standing in for the DON, so `PriceGuard` exercises the exact on-chain verification path it uses
on Base. On Base, `PriceGuard` points at Chainlink's deployed VerifierProxy instead.
