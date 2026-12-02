# UHI11 Hookathon submission checklist — Qorvex

Working list for the Uniswap Hook Incubator Cohort 11 submission. `[x]` = done and verified in this repository,
`[ ]` = open. Items marked **(confirm)** depend on the official UHI11 brief from Atrium Academy (deadline, required
chains, sponsor bounty rules, form fields), which should be checked against the cohort's submission page.

## 1. Rules and scope (confirm first)

- [ ] **(confirm)** Submission deadline, form/portal and judging criteria
- [ ] **(confirm)** Track/theme Qorvex is entered in (the PRD cites the 2026 Request for Hooks, UHI11 theme)
- [ ] **(confirm)** Required or preferred chain. Qorvex targets **Base** (PRD); if UHI11 requires Unichain, add a Unichain
      Sepolia deployment (the scripts are Base-specific today)
- [ ] **(confirm)** Sponsor/partner bounties being claimed and each one's proof requirement (deployed contract, tx link,
      specific feature) — candidates: Uniswap v4, Reactive Network, Chainlink, Brevis, EAS, Morpho, Coinbase, Panoptic,
      Zodiac/Safe, Base
- [ ] **(confirm)** Team members and contact details for the form

## 2. Repository

- [x] Public GitHub repository with the full product (contracts, SDK, services, circuits, app)
- [x] README in the cohort format (what it is, how it works, deployed contracts, partner integrations with file
      references and verify steps, tech stack, quick start, testing, structure, key features, demo, roadmap, license)
- [ ] Add a `LICENSE` file (sources are SPDX MIT; README links MIT)
- [ ] Merge `claude/blissful-darwin-501mcq` into the default branch (or point the submission at the branch)
- [ ] Repository description, topics and website link on GitHub
- [x] Pinned third-party sources as submodules; `git clone --recurse-submodules` builds
- [x] Implementation report with status, verification, decisions and limitations (`docs/REPORT.md`)

## 3. Contracts and tests

- [x] Uniswap v4 hook with mandate enforcement, exit parity, spaced TWAP, donation rejection
- [x] Release 1–4 modules (vault, registry, intents, price guard, passports, sentinel, Reactive, Morpho, migration,
      UniswapX filler, tips, voting, share classes, Brevis apps, Zodiac condition, collateral oracle)
- [x] `forge test`: 153 tests, 23 suites passing (third-party integrations exercised against their real code)
- [x] SDK tests (21), Brevis circuit tests, 34/34 end-to-end checks on the live local stack
- [ ] Fork tests against **live Base Sepolia** contracts (PoolManager, Morpho Blue, Coinbase indexer) like the cohort's
      fork-test convention — the deployment itself has been rehearsed on a Base Sepolia fork
- [ ] Gas report table for the README (checkpoint ≈ 1M gas is the outlier; consider optimising)

## 4. Testnet deployment (Base Sepolia)

- [x] Deployment scripts against the official Base Sepolia contracts (`DeployTestnet`, `DeployTestnetExtras`)
- [x] Full rehearsal on an anvil fork of Base Sepolia (all three stages succeed)
- [x] Operator keys generated (`scripts/testnet-keys.sh`, kept out of git)
- [ ] Fund the deployer with ~0.05 Base Sepolia ETH and run `scripts/testnet-deploy.sh`
- [ ] Commit `contracts/deployments/base-sepolia.json` (currently gitignored with the local file; allow this one)
- [ ] Fill the README **Deployed Contracts** table with addresses and Basescan links
- [ ] Verify contracts on Basescan (needs a Basescan/Etherscan API key)
- [ ] Reactive Network: deploy `QorvexCallback` on Base Sepolia and `QorvexReactive` on Reactive Lasna
      (`script/DeployReactive.s.sol`), authorise it with `SentinelModule.setTrigger`, fund with test REACT, and capture
      a callback tx whose sender is the Reactive callback proxy (the cohort's proof convention)
- [ ] Chainlink Data Streams: request testnet API credentials and switch the price guard to Chainlink's VerifierProxy
      (`0x8Ac491b7…75f9`); until then the operator-held oracle set signs reports (documented in the README)
- [ ] Brevis: compile the circuits with the Brevis SDK and register the vk hashes, or document the local bridge
      (already documented) if gateway access is not available before the deadline

## 5. Live demo

- [ ] Host the services (`scripts/testnet-services.sh`: indexer, relay, keeper, filler, price pusher, faucet) on a
      server with a persistent disk and the operator keys
- [ ] Host the app (static build: `npm run build -w @qorvex/app` with `VITE_API_URL` and `VITE_RPC_URL`), e.g. Vercel /
      Netlify / Railway, and put the URL in the README **Live Demo** link
- [ ] Smoke-test the hosted demo end to end: connect wallet on Base Sepolia, faucet, deposit, curator intent executes,
      checkpoint/passport, swap via UniswapX, class deposit, borrow on Morpho Blue, withdraw
- [ ] Get a Coinbase "Verified Account" attestation on Base Sepolia for a demo wallet (verified senior class)
- [ ] Seed the testnet with an epoch or two of history (the epoch is 24 h; schedule the deploy accordingly)

## 6. Demo video and pitch

- [ ] Record the demo video (keep within the cohort's length limit — **(confirm)**): problem → mandate → signed intent
      executing on-chain → alpha ledger + EAS passport → exit parity under a derisk → one or two release 3/4 features
- [ ] Show on-chain proof in the video: Basescan txs for the intent execution, checkpoint attestation, Reactive callback
- [ ] Upload (YouTube/Loom), set it public/unlisted, link it in the README **Demo Video** link
- [ ] Pitch deck or one-pager if requested **(confirm)**: problem, solution, how the hook works, partner integrations,
      traction/next steps

## 7. Submission form

- [ ] Project name, tagline and description (README "What is Qorvex?" works as the long description)
- [ ] Links: repository, live demo, demo video, deployed contract addresses
- [ ] Partner integrations claimed, each with file references and proof links (README **Partner Integrations**)
- [ ] Team information
- [ ] Submit before the deadline and keep the services running through judging

## 8. Known limitations to state openly in the submission

- Oracle on testnet is an operator-held signer set until Chainlink Data Streams credentials arrive
- Brevis proofs are checked locally by the bridge (hosted gateway not reachable during the build)
- Hooks Routing Rebate is an off-chain program enrolment, not code
- Not audited; mainnet launch is gated on audits per PRD §13
