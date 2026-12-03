import type { ReactNode } from 'react';
import { Link } from 'react-router-dom';

// ------------------------------------------------------------------ building blocks

export function Callout({ tone = 'note', title, children }: { tone?: 'tip' | 'note' | 'warn'; title?: string; children: ReactNode }) {
  const label = title ?? (tone === 'tip' ? 'Tip' : tone === 'warn' ? 'Heads up' : 'Good to know');
  return (
    <aside className={`doc-callout ${tone}`}>
      <div className="doc-callout-title">{label}</div>
      <div>{children}</div>
    </aside>
  );
}

export function Steps({ children }: { children: ReactNode }) {
  return <ol className="doc-steps">{children}</ol>;
}

export function Step({ title, children }: { title: string; children?: ReactNode }) {
  return (
    <li>
      <div className="doc-step-title">{title}</div>
      {children && <div className="doc-step-body">{children}</div>}
    </li>
  );
}

/** A button that opens the relevant screen of the app. */
export function OpenApp({ to, children }: { to: string; children: ReactNode }) {
  return (
    <Link to={to} className="btn sm doc-open">
      {children} <span className="arr">→</span>
    </Link>
  );
}

function Cards({ children }: { children: ReactNode }) {
  return <div className="doc-cards">{children}</div>;
}

function CardLink({ to, title, children }: { to: string; title: string; children: ReactNode }) {
  return (
    <Link to={to} className="doc-card spot">
      <div className="doc-card-title">
        {title} <span className="arr">→</span>
      </div>
      <p>{children}</p>
    </Link>
  );
}

function Term({ children }: { children: ReactNode }) {
  return <strong className="doc-term">{children}</strong>;
}

const scan = (a: string) => `https://sepolia.basescan.org/address/${a}#code`;
function Addr({ a }: { a: string }) {
  return (
    <a className="mono doc-addr" href={scan(a)} target="_blank" rel="noreferrer">
      {a}
    </a>
  );
}

// ------------------------------------------------------------------ pages

export type Doc = { slug: string; group: string; title: string; lead: string; minutes: number; keywords: string; body: ReactNode };

export const DOCS: Doc[] = [
  {
    slug: 'welcome',
    group: 'Getting started',
    title: 'Welcome to Qorvex',
    lead: 'Qorvex lets you put liquidity to work with a professional manager, without having to trust them. Here is the whole idea in two minutes.',
    minutes: 2,
    keywords: 'intro overview what is qorvex about',
    body: (
      <>
        <h2>What Qorvex does</h2>
        <p>
          Providing liquidity on Uniswap earns trading fees, but it only works well if someone keeps adjusting the price range. Qorvex vaults are run by{' '}
          <Term>curators</Term>: professional liquidity managers who do that work for you.
        </p>
        <p>What makes Qorvex different is that the rules are not promises. They are code:</p>
        <ul>
          <li>
            <strong>The rules are enforced on-chain.</strong> Every vault publishes a <Term>mandate</Term> (how wide its range can be, how often it can
            trade, how much slippage it may take). The Uniswap v4 hook checks every move against it and rejects anything outside it.
          </li>
          <li>
            <strong>Curators are paid for skill, not luck.</strong> Each vault is compared with simply holding the tokens you deposited. Curators only
            earn a fee on the part of the return that beats that benchmark.
          </li>
          <li>
            <strong>You can always leave first.</strong> Withdrawals never depend on an oracle, a keeper or the curator, and depositors are paid out
            ahead of the curator’s own capital.
          </li>
        </ul>

        <h2>Who it’s for</h2>
        <Cards>
          <CardLink to="/docs/quick-start" title="I want to deposit">
            Make your first deposit on the testnet in about five minutes.
          </CardLink>
          <CardLink to="/docs/launch-a-vault" title="I manage liquidity">
            Launch a vault, publish a mandate and build a track record.
          </CardLink>
          <CardLink to="/docs/allocators" title="I allocate capital">
            Route a Morpho vault’s capital into Qorvex by curator passport.
          </CardLink>
          <CardLink to="/docs/how-it-works" title="Just curious">
            See how the pieces fit together, from mandate to payout.
          </CardLink>
        </Cards>

        <Callout tone="warn" title="Testnet only">
          Qorvex currently runs on Base Sepolia, a test network. The tokens have no real value, and the contracts have not been audited yet. Please do not
          send real funds.
        </Callout>
      </>
    ),
  },
  {
    slug: 'quick-start',
    group: 'Getting started',
    title: 'Quick start: your first deposit',
    lead: 'Go from zero to a live vault position in about five minutes. You only need a browser wallet.',
    minutes: 5,
    keywords: 'start begin metamask wallet faucet test tokens base sepolia first deposit tutorial setup',
    body: (
      <>
        <h2>Before you start</h2>
        <p>You need a browser wallet such as MetaMask, Rabby or Coinbase Wallet, and a little Base Sepolia ETH to pay for gas.</p>
        <Callout tone="tip" title="Getting test ETH">
          Search for a “Base Sepolia faucet” (Coinbase, Alchemy and QuickNode all run one). A small amount, around 0.01 ETH, covers many transactions.
        </Callout>

        <h2>Five steps to your first position</h2>
        <Steps>
          <Step title="Open the app and connect your wallet">
            Click <strong>Launch app</strong>, then <strong>Connect wallet</strong> in the top-right corner and pick your wallet. Make sure your wallet
            is set to the Base Sepolia network.
          </Step>
          <Step title="Get test tokens">
            In the left sidebar, click <strong>Faucet → my wallet</strong>. You receive 100 test WETH and 300,000 test USDC to play with.
          </Step>
          <Step title="Choose a vault">
            Open <strong>Explore vaults</strong>. Vaults are ranked by how much they beat simply holding the tokens, not by APR. Click one to see its
            mandate, history and live position.
          </Step>
          <Step title="Deposit">
            In the <strong>Deposit</strong> panel, enter amounts for both tokens (or switch to <strong>One token (zap)</strong> and use just one). Click{' '}
            <strong>Sign once with Permit2 &amp; deposit</strong> and confirm in your wallet.
          </Step>
          <Step title="Watch it work">
            Open <strong>Portfolio</strong> to see your position next to what you would have if you had just held your tokens. That difference is what
            the curator is paid on.
          </Step>
        </Steps>
        <div className="row">
          <OpenApp to="/explore">Open Explore vaults</OpenApp>
          <OpenApp to="/portfolio">Open Portfolio</OpenApp>
        </div>

        <h2>Taking your funds out</h2>
        <p>
          On the vault page, use the <strong>Withdraw</strong> panel: enter the shares to redeem (or click <strong>Max</strong>) and confirm. See{' '}
          <Link to="/docs/withdrawing">Withdrawing</Link> for how exits work when markets are moving.
        </p>
      </>
    ),
  },
  {
    slug: 'how-it-works',
    group: 'Getting started',
    title: 'How Qorvex works',
    lead: 'The life of a vault, from a published mandate to a curator getting paid, and who does what along the way.',
    minutes: 4,
    keywords: 'lifecycle architecture roles hook vault intent checkpoint epoch flow',
    body: (
      <>
        <h2>The five stages</h2>
        <Steps>
          <Step title="Publish">
            A curator launches a vault with a <Term>mandate</Term>: range limits, how often and how much it may rebalance, maximum slippage and cost,
            capacity, performance fee and a bond the curator puts up.
          </Step>
          <Step title="Deposit">
            You add tokens. Qorvex records the exact tokens you put in as your <Term>HODL basket</Term>, the benchmark the vault is measured against.
          </Step>
          <Step title="Intend">
            When the curator wants to move the range, they sign a <Term>rebalance intent</Term> with a key that can stay offline. Nobody needs to hand
            the curator control of the funds.
          </Step>
          <Step title="Execute">
            Anyone can submit a signed intent: a keeper, Reactive Network’s automation, or you. The vault checks the signature, checks prices agree, and
            checks every mandate rule. Only then does it move liquidity.
          </Step>
          <Step title="Checkpoint">
            Once per <Term>epoch</Term> (a day in the demo vault), the vault compares its value with the HODL basket, pays the curator a share of any
            outperformance, and records the result on the curator’s public passport.
          </Step>
        </Steps>

        <h2>Who does what</h2>
        <div className="doc-table">
          <table>
            <thead>
              <tr>
                <th>Role</th>
                <th>What they do</th>
                <th>What they can’t do</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <td>Depositor</td>
                <td>Deposits, withdraws, votes against risky mandate changes</td>
                <td>Nothing is locked: you can always exit</td>
              </tr>
              <tr>
                <td>Curator</td>
                <td>Signs rebalance intents inside the mandate</td>
                <td>Move funds outside the mandate, or withdraw ahead of depositors</td>
              </tr>
              <tr>
                <td>Sentinel</td>
                <td>Emergency actions: pull liquidity to safety, freeze or replace a curator</td>
                <td>Take funds; every power is bounded and re-checked on-chain</td>
              </tr>
              <tr>
                <td>Anyone</td>
                <td>Submit signed intents, run checkpoints, process the exit queue</td>
                <td>Change the outcome: these are public, rule-checked functions</td>
              </tr>
            </tbody>
          </table>
        </div>
        <Callout tone="note">
          Because every maintenance task is public, a vault never depends on one company’s servers staying online. Keepers and Reactive Network just
          make things faster.
        </Callout>
      </>
    ),
  },

  // ---------------------------------------------------------------- depositors
  {
    slug: 'depositing',
    group: 'Depositors',
    title: 'Depositing',
    lead: 'Add both tokens, or zap in with just one. Either way you sign once and get vault shares back.',
    minutes: 3,
    keywords: 'deposit zap permit2 shares both tokens one token approve',
    body: (
      <>
        <h2>Two ways to deposit</h2>
        <ul>
          <li>
            <strong>Both tokens.</strong> Enter amounts of each token. The vault takes them in its current ratio and refunds whatever doesn’t fit, rounded
            in the vault’s favour so existing depositors are never diluted.
          </li>
          <li>
            <strong>One token (zap).</strong> Pick one token and an amount. Part of it is swapped into the other token inside the same transaction, with
            slippage limited against the guarded reference price.
          </li>
        </ul>
        <Callout tone="tip" title="One signature with Permit2">
          With <strong>Sign once with Permit2 &amp; deposit</strong>, you approve and deposit in a single step instead of separate approvals for each
          token.
        </Callout>

        <h2>What you see before confirming</h2>
        <p>
          The deposit panel shows the exact tokens the vault will take, the shares you will receive, and the price used. Deposits are priced at the{' '}
          <Term>reference price</Term> (the time-weighted average checked against Chainlink), never at a spot price someone could push around.
        </p>

        <h2>When deposits pause</h2>
        <p>
          If the pool price, the average price and Chainlink disagree, deposits wait until they agree again. This protects you from entering at a
          manipulated price. Withdrawals are not affected.
        </p>
        <OpenApp to="/explore">Pick a vault</OpenApp>
      </>
    ),
  },
  {
    slug: 'reading-a-vault',
    group: 'Depositors',
    title: 'Reading a vault page',
    lead: 'What every number on a vault page means, and what to look for before you deposit.',
    minutes: 4,
    keywords: 'vault page alpha index high water mark tvl epoch position range spot twap chainlink mandate executed intents ledger',
    body: (
      <>
        <h2>The headline numbers</h2>
        <dl className="doc-dl">
          <dt>TVL</dt>
          <dd>Total value in the vault, and how close it is to its capacity.</dd>
          <dt>Alpha index (E)</dt>
          <dd>
            Vault value divided by the value of the tokens depositors would hold had they never deposited. Above 1.0 means the curator is beating
            holding. Market moves cancel out, so this measures skill.
          </dd>
          <dt>High-water mark</dt>
          <dd>The best alpha index the vault has paid fees on. The curator earns nothing until the vault climbs above it again.</dd>
          <dt>Epoch</dt>
          <dd>The current accounting period, and how many rebalances the curator has used out of what the mandate allows.</dd>
        </dl>

        <h2>The position bar</h2>
        <p>The bar shows where the vault’s liquidity sits and where the price is:</p>
        <ul>
          <li>
            <span className="doc-swatch" style={{ background: 'var(--lime)' }} /> the vault’s current range
          </li>
          <li>
            <span className="doc-swatch" style={{ background: 'var(--text)' }} /> the live pool price (spot)
          </li>
          <li>
            <span className="doc-swatch" style={{ background: 'var(--warn)' }} /> the time-weighted average price (TWAP)
          </li>
          <li>
            <span className="doc-swatch" style={{ background: 'var(--sky)' }} /> the Chainlink price
          </li>
        </ul>
        <p>When the three price markers sit together, prices agree and the vault operates normally.</p>

        <h2>The mandate</h2>
        <p>
          The mandate card lists every rule in plain language: how wide the range can be, how often the curator may rebalance, how much liquidity can
          move at once, the slippage and cost limits, the fee, and the curator’s bond. These rules are enforced by the contracts, not by the curator’s
          good will.
        </p>

        <h2>History</h2>
        <p>
          <strong>Executed intents</strong> lists every rebalance with its range, size, swap and cost. <strong>Alpha vs HODL</strong> charts the
          alpha index over time once checkpoints have run.
        </p>
      </>
    ),
  },
  {
    slug: 'withdrawing',
    group: 'Depositors',
    title: 'Withdrawing',
    lead: 'You can always exit. Most withdrawals are instant; in a fast market they are queued and paid before the curator.',
    minutes: 3,
    keywords: 'withdraw exit queue redeem instant queued exit parity in kind',
    body: (
      <>
        <h2>How to withdraw</h2>
        <Steps>
          <Step title="Open the vault page">Find your vault from Explore or Portfolio.</Step>
          <Step title="Enter shares">
            In the <strong>Withdraw</strong> panel, type how many shares to redeem or click <strong>Max</strong>.
          </Step>
          <Step title="Choose what to receive">
            <strong>Both tokens (in kind)</strong> returns your share of each token. You can also pick <strong>All WETH</strong> or{' '}
            <strong>All USDC</strong> to have the rest swapped for you (zap).
          </Step>
          <Step title="Confirm">The panel shows the estimated value and whether the exit is instant or queued.</Step>
        </Steps>

        <h2>Instant or queued</h2>
        <p>
          When the pool price is close to its average, your withdrawal is <strong>instant</strong>. If the price has just jumped, your exit is{' '}
          <strong>queued</strong> and processed shortly after, so nobody can use a price spike against other depositors.
        </p>
        <Callout tone="note" title="Exit parity">
          Queued exits are always served <strong>before any curator capital</strong> leaves the vault, and the hook blocks the curator from removing
          liquidity while depositors are waiting. Queued exits pay in kind, so choose “Both tokens”.
        </Callout>
        <p>
          Withdrawals never depend on the oracle, on a paused curator or on a pending mandate change. If keepers are slow, anyone can process the queue
          from the vault page’s <strong>Upkeep</strong> panel.
        </p>
      </>
    ),
  },
  {
    slug: 'share-classes',
    group: 'Depositors',
    title: 'Share classes',
    lead: 'Some vaults offer different ways to hold the same strategy: more protected, more upside, verified-only, or hedged.',
    minutes: 3,
    keywords: 'senior junior tranche verified coinbase hedged panoptic class token',
    body: (
      <>
        <p>Every vault has a Standard class. Curators can attach extra classes from the curator console; when they do, you’ll see them on the vault page.</p>
        <div className="doc-table">
          <table>
            <thead>
              <tr>
                <th>Class</th>
                <th>Best for</th>
                <th>How it works</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <td>Standard</td>
                <td>Most depositors</td>
                <td>Plain pro-rata exposure to the vault.</td>
              </tr>
              <tr>
                <td>Senior</td>
                <td>Lower risk</td>
                <td>Keeps most of its alpha; the junior pool covers its shortfall up to a cover cap.</td>
              </tr>
              <tr>
                <td>Junior</td>
                <td>More upside</td>
                <td>Covers the senior class’s shortfalls first, and in return receives part of the senior class’s alpha.</td>
              </tr>
              <tr>
                <td>Verified senior</td>
                <td>Verified wallets</td>
                <td>The senior class, holdable only by wallets with a Coinbase “Verified Account” attestation.</td>
              </tr>
              <tr>
                <td>Hedged</td>
                <td>Less price exposure</td>
                <td>Pairs the position with a Panoptic option hedge that offsets part of its exposure to the first token.</td>
              </tr>
            </tbody>
          </table>
        </div>
        <p>
          Class deposits and redemptions happen in the <strong>Share classes</strong> card on the vault page. Class tokens follow the vault’s normal exit
          rules.
        </p>
      </>
    ),
  },
  {
    slug: 'migrate',
    group: 'Depositors',
    title: 'Migrating a position',
    lead: 'Already providing liquidity elsewhere? Move it into a Qorvex vault in a single transaction.',
    minutes: 2,
    keywords: 'migrate uniswap v3 v4 aerodrome slipstream gamma arrakis move position',
    body: (
      <>
        <h2>Supported sources</h2>
        <p>Uniswap v3, Uniswap v4, Aerodrome Slipstream, Gamma vaults and Arrakis V2 vaults.</p>
        <h2>What happens</h2>
        <Steps>
          <Step title="Pick your source and position">Open Migrate, choose where the position lives, and select it.</Step>
          <Step title="Approve once">Allow the migration router to manage that position.</Step>
          <Step title="Migrate">
            In one transaction your fees are claimed, the old position is closed, and the tokens are deposited into the Qorvex vault.
          </Step>
        </Steps>
        <Callout tone="tip">Your HODL benchmark starts from the tokens actually migrated, so the comparison is fair from day one.</Callout>
        <OpenApp to="/migrate">Open Migrate</OpenApp>
      </>
    ),
  },
  {
    slug: 'borrow',
    group: 'Depositors',
    title: 'Borrowing against your shares',
    lead: 'Use vault shares as collateral for a USDC loan on Morpho Blue, without withdrawing.',
    minutes: 2,
    keywords: 'borrow lend morpho blue loan collateral usdc lltv liquidation',
    body: (
      <>
        <Steps>
          <Step title="Supply collateral">On the Borrow page, enter how many vault shares to supply and confirm.</Step>
          <Step title="Borrow USDC">Enter an amount up to the shown borrowable limit and confirm.</Step>
          <Step title="Repay any time">Use Repay all, then withdraw your collateral.</Step>
        </Steps>
        <h2>How shares are valued</h2>
        <p>
          Shares are priced at the guarded reference price (pool, average and Chainlink prices must agree) minus a safety haircut. They are never priced
          at a spot price that could be manipulated.
        </p>
        <Callout tone="warn" title="Liquidation risk">
          If your loan grows too large relative to your collateral’s value, the position can be liquidated by Morpho. Keep a buffer below the maximum
          loan-to-value (77% in the demo market).
        </Callout>
        <OpenApp to="/lend">Open Borrow</OpenApp>
      </>
    ),
  },
  {
    slug: 'swap',
    group: 'Depositors',
    title: 'Swapping with UniswapX',
    lead: 'Gasless swaps that also help vaults: your order can be matched directly against a vault’s rebalance.',
    minutes: 2,
    keywords: 'swap uniswapx gasless dutch auction order filler netting',
    body: (
      <>
        <p>
          You sign a Dutch-auction order instead of sending a transaction, so you don’t pay gas. Qorvex’s filler then either matches it against a vault
          rebalance that needs the opposite trade (the vault saves its swap cost and you still get at least your price), or fills it through the Qorvex
          pool, paying its liquidity providers.
        </p>
        <OpenApp to="/swap">Open Swap</OpenApp>
      </>
    ),
  },

  // ---------------------------------------------------------------- curators
  {
    slug: 'launch-a-vault',
    group: 'Curators',
    title: 'Launching a vault',
    lead: 'Publish your mandate, put up your bond and open for deposits, all from the curator console.',
    minutes: 4,
    keywords: 'curator launch create vault mandate bond fee capacity range frequency slippage',
    body: (
      <>
        <h2>Designing your mandate</h2>
        <p>Your mandate is the contract between you and your depositors. It sets:</p>
        <ul>
          <li>
            <strong>Range limits:</strong> the narrowest and widest range you may use, and how far it may sit from the reference price.
          </li>
          <li>
            <strong>Activity limits:</strong> how often you may rebalance, the minimum gap between rebalances, and how much liquidity may move at once
            and per epoch.
          </li>
          <li>
            <strong>Execution limits:</strong> maximum slippage, maximum swap size relative to pool depth, and a cost cap per rebalance.
          </li>
          <li>
            <strong>Economics:</strong> your performance fee (a share of alpha only), the vault’s capacity, and your bond.
          </li>
        </ul>
        <Callout tone="tip" title="Your bond">
          The bond is the vault’s first, junior shares. If the vault breaches its declared maximum drawdown, or you break a rule, part of it can be
          slashed and handed to depositors. It is the strongest signal of commitment you can give.
        </Callout>
        <h2>Launch it</h2>
        <Steps>
          <Step title="Open the curator console">Go to Curator console → Launch a vault.</Step>
          <Step title="Fill in the mandate">Start from the defaults and adjust each limit.</Step>
          <Step title="Create the vault">
            Click <strong>Create vault &amp; publish mandate</strong>. The pool is created at the verified oracle price.
          </Step>
        </Steps>
        <Callout tone="note" title="Changing your mandate later">
          Changes that reduce risk apply immediately. Changes that increase risk wait out a timelock (48 hours in the demo), during which depositors can
          exit or vote to block them.
        </Callout>
        <OpenApp to="/curator">Open curator console</OpenApp>
      </>
    ),
  },
  {
    slug: 'intents',
    group: 'Curators',
    title: 'Running your strategy with intents',
    lead: 'You never hold a hot key. Sign a rebalance intent, and anyone can execute it once it passes every rule.',
    minutes: 4,
    keywords: 'intent sign eip-712 pre-flight relay intent board tip executor keeper reactive hsm safe cold key',
    body: (
      <>
        <h2>The flow</h2>
        <Steps>
          <Step title="Propose a range">
            On the Strategy desk, set the half-width, centre offset and maximum slippage. The preview bar shows the new range against the current
            prices.
          </Step>
          <Step title="Check the pre-flight">
            Every mandate rule is evaluated live: signature window, price agreement, range width, rebalance interval, slippage, liquidity moved, cost
            cap and more. All checks should be green.
          </Step>
          <Step title="Sign">
            Click <strong>Sign intent (EIP-712)</strong> with your vault’s signing key. It can be an ordinary wallet, a Safe or a hardware/HSM key, and
            it can stay offline the rest of the time.
          </Step>
          <Step title="It gets executed">
            The intent is posted to the public relay and the on-chain intent board. Keepers, Reactive Network or anyone else can submit it; the vault
            re-checks everything before moving liquidity.
          </Step>
        </Steps>
        <h2>Tips for executors</h2>
        <p>You can attach a tip, paid in shares from your tip escrow, to whoever executes the intent. Useful when you want fast execution.</p>
        <Callout tone="note" title="Safety built in">
          Each intent has a nonce and a validity window, and is bound to one vault on one chain, so it can’t be replayed or reused elsewhere. If a
          check fails at execution time, nothing moves and the rejection is recorded.
        </Callout>
        <Callout tone="tip" title="Automating">
          Automated strategies can use the SDK (<code>preflightIntent</code>, <code>signIntent</code>) to produce the same pre-checked intents.
        </Callout>
      </>
    ),
  },
  {
    slug: 'fees-and-passports',
    group: 'Curators',
    title: 'Fees, passports and your track record',
    lead: 'How you get paid, and how your record follows you from vault to vault.',
    minutes: 3,
    keywords: 'fee performance alpha high water mark passport eas tier new proven established attestation slashing',
    body: (
      <>
        <h2>How fees work</h2>
        <p>
          At each checkpoint the vault compares its value with the depositors’ HODL basket. If the alpha index is above the high-water mark, you earn
          your performance fee on the difference, paid in new shares. There is no management fee and no deposit or withdrawal fee.
        </p>
        <Callout tone="note">
          Example: with a 10% fee, if the vault beats holding by 2% over an epoch above its high-water mark, you earn 10% of that 2%. If it trails
          holding, you earn nothing until it recovers.
        </Callout>
        <h2>Your passport</h2>
        <p>
          Every epoch is written to your <Term>curator passport</Term> on the Ethereum Attestation Service (EAS), chained so the history can’t be
          edited. Passports carry a tier (<strong>New</strong>, <strong>Proven</strong>, <strong>Established</strong>) that sets how much capital
          your vaults can accept. Any vault, allocator or app can read them.
        </p>
        <h2>Bringing history with you</h2>
        <p>
          Already have a record elsewhere? <Link to="/docs/safe-and-brevis">Import it with Brevis</Link> so it counts toward your passport.
        </p>
      </>
    ),
  },
  {
    slug: 'safe-and-brevis',
    group: 'Curators',
    title: 'Safe policies and proven track records',
    lead: 'Turn your mandate into a Safe permission policy, and prove your history or backtests with zero-knowledge proofs.',
    minutes: 3,
    keywords: 'zodiac roles safe policy brevis zk proof backtest track record import',
    body: (
      <>
        <h2>Safe policy (Zodiac Roles)</h2>
        <p>
          Manage other positions from a Safe? The curator console compiles your mandate into a Zodiac Roles policy, so the same limits bind your Safe’s
          Uniswap positions. You get a coverage report showing which rules the Safe enforces, and a file you can import into Safe’s Transaction
          Builder.
        </p>
        <h2>Track records and private backtests (Brevis)</h2>
        <ul>
          <li>
            <strong>Import a track record:</strong> prove your past on-chain performance and credit it to your passport.
          </li>
          <li>
            <strong>Publish a ZK backtest:</strong> prove how a strategy would have performed while keeping the strategy itself private.
          </li>
        </ul>
        <Callout tone="note" title="On testnet">Proofs are checked by a demo bridge rather than Brevis’ hosted gateway.</Callout>
        <div className="row">
          <OpenApp to="/curator">Open curator console</OpenApp>
          <OpenApp to="/records">Open track records</OpenApp>
        </div>
      </>
    ),
  },

  // ---------------------------------------------------------------- safety & capital
  {
    slug: 'safety',
    group: 'Safety & governance',
    title: 'How your funds are protected',
    lead: 'Several independent layers keep a vault safe, even if a curator, an oracle or a keeper fails.',
    minutes: 4,
    keywords: 'safety security price guard sentinel derisk freeze veto slash timelock vote reactive oracle protection',
    body: (
      <>
        <h2>1. The price guard</h2>
        <p>
          Deposits, rebalances and fee payments only happen when three prices agree: the live pool price, a time-weighted average recorded by the hook,
          and a verified Chainlink Data Streams report. A single manipulated price can’t move your money.
        </p>
        <h2>2. The mandate</h2>
        <p>Every rebalance is checked against the vault’s published rules before and after it executes. Anything outside them is rejected.</p>
        <h2>3. The sentinel</h2>
        <p>A sentinel monitors vaults and holds bounded emergency powers:</p>
        <ul>
          <li>
            <strong>Derisk:</strong> pull liquidity out of the pool into the vault’s idle balance.
          </li>
          <li>
            <strong>Freeze</strong> a curator for a set time, or <strong>widen</strong> the range to a safe width.
          </li>
          <li>
            <strong>Veto</strong> a mandate change, <strong>slash</strong> a curator’s bond, or propose a replacement curator.
          </li>
        </ul>
        <p>Reactive Network can trigger a derisk automatically on a large price move; the contract re-checks the move on-chain before acting.</p>
        <h2>4. Depositor voice</h2>
        <p>
          Risk-increasing mandate changes wait out a timelock. During it you can exit, or lock your shares to object: if objections reach 20% of
          depositor-owned supply, the change is blocked. Locked shares keep their exposure and unlock instantly.
        </p>
        <h2>5. A dead-man switch</h2>
        <p>If a curator goes silent for several epochs, anyone can move the vault’s liquidity to a safe range.</p>
        <Callout tone="warn" title="Not audited yet">
          These protections are tested extensively but have not been through an external audit. Qorvex is testnet-only until it has.
        </Callout>
      </>
    ),
  },
  {
    slug: 'allocators',
    group: 'Safety & governance',
    title: 'For allocators',
    lead: 'Route a Morpho Vault V2’s capital into Qorvex vaults, gated by curator passports, under your own caps and timelocks.',
    minutes: 2,
    keywords: 'allocator morpho vault v2 adapter allocate deallocate passport gate',
    body: (
      <>
        <p>
          The Qorvex adapter plugs into a Morpho Vault V2. Allocating swaps part of the single asset (for example USDC) into the pair and deposits it in
          one step; deallocating redeems and swaps back. The adapter can require a minimum passport tier, and Qorvex’s exit parity applies to it like
          any depositor.
        </p>
        <p>Curator passports are machine-readable through the API and on EAS, so you can build your own selection rules.</p>
        <OpenApp to="/allocator">Open Allocators</OpenApp>
      </>
    ),
  },

  // ---------------------------------------------------------------- reference
  {
    slug: 'glossary',
    group: 'Reference',
    title: 'Glossary',
    lead: 'Plain-language definitions of every term you’ll meet in Qorvex.',
    minutes: 3,
    keywords: 'glossary terms definitions dictionary',
    body: (
      <dl className="doc-dl">
        <dt>Alpha</dt>
        <dd>The part of a vault’s return that beats simply holding the deposited tokens.</dd>
        <dt>Alpha index (E)</dt>
        <dd>Vault value ÷ HODL value. 1.05 means the vault is 5% ahead of holding.</dd>
        <dt>Bond</dt>
        <dd>Shares the curator puts up as first-loss capital. Can be slashed to depositors.</dd>
        <dt>Checkpoint</dt>
        <dd>The once-per-epoch update that measures alpha, settles fees and writes the passport.</dd>
        <dt>Curator</dt>
        <dd>The professional who manages a vault’s range by signing intents.</dd>
        <dt>Epoch</dt>
        <dd>A vault’s accounting period (one day in the demo vault).</dd>
        <dt>Exit parity</dt>
        <dd>The guarantee that depositors are paid out before any curator capital leaves.</dd>
        <dt>High-water mark</dt>
        <dd>The highest alpha index fees have been paid on. No fees until the vault exceeds it again.</dd>
        <dt>HODL basket</dt>
        <dd>The exact tokens you deposited: the benchmark your position is measured against.</dd>
        <dt>Hook</dt>
        <dd>A Uniswap v4 contract that runs checks on every pool action. Qorvex’s hook enforces vault-only liquidity, exit parity and the price average.</dd>
        <dt>Intent</dt>
        <dd>A signed instruction from the curator describing a rebalance. Anyone can submit it; the vault checks it.</dd>
        <dt>Mandate</dt>
        <dd>A vault’s published, enforced rules.</dd>
        <dt>Passport</dt>
        <dd>A curator’s public, on-chain track record (EAS attestations) with a tier.</dd>
        <dt>Reference price</dt>
        <dd>The guarded price used for deposits and valuations: the average price, confirmed by Chainlink.</dd>
        <dt>Sentinel</dt>
        <dd>The role with bounded emergency powers to protect depositors.</dd>
        <dt>TWAP</dt>
        <dd>Time-weighted average price, recorded by the hook at spaced intervals so it’s hard to manipulate.</dd>
        <dt>Zap</dt>
        <dd>Depositing with a single token; part of it is swapped automatically.</dd>
      </dl>
    ),
  },
  {
    slug: 'faq',
    group: 'Reference',
    title: 'FAQ',
    lead: 'Quick answers to the questions people ask most.',
    minutes: 3,
    keywords: 'faq questions help troubleshooting problems',
    body: (
      <div className="doc-faq">
        <details open>
          <summary>Is this real money?</summary>
          <p>No. Qorvex runs on Base Sepolia, a test network. The faucet tokens have no value.</p>
        </details>
        <details>
          <summary>Why is my deposit disabled?</summary>
          <p>
            Usually because the prices don’t agree right now (the vault page shows a warning badge instead of “prices agree”), or the vault is at
            capacity. Wait a moment and try again. Withdrawals are never blocked this way.
          </p>
        </details>
        <details>
          <summary>Why was my withdrawal queued?</summary>
          <p>
            The pool price moved away from its average, so your exit waits briefly to protect other depositors. Queued exits are paid before any
            curator capital. Anyone can process the queue from the vault’s Upkeep panel.
          </p>
        </details>
        <details>
          <summary>What do I pay?</summary>
          <p>
            Only gas, plus the curator’s performance fee on alpha above the high-water mark. No management, deposit or withdrawal fees.
          </p>
        </details>
        <details>
          <summary>The faucet button is missing.</summary>
          <p>Connect your wallet first; the faucet sends tokens to the connected address. It only appears on test networks.</p>
        </details>
        <details>
          <summary>My wallet is on the wrong network.</summary>
          <p>Switch to Base Sepolia (chain ID 84532) in your wallet, then reload the app.</p>
        </details>
        <details>
          <summary>Can a curator run off with funds?</summary>
          <p>
            No. Curators only sign intents, and the vault rejects anything outside the mandate. They cannot withdraw depositors’ funds, and the hook
            blocks them from removing liquidity while depositors wait to exit.
          </p>
        </details>
        <details>
          <summary>Has Qorvex been audited?</summary>
          <p>Not yet. It is tested extensively, and mainnet launch is gated on independent audits.</p>
        </details>
      </div>
    ),
  },
  {
    slug: 'contracts',
    group: 'Reference',
    title: 'Networks and contracts',
    lead: 'Where Qorvex is deployed. Every Qorvex contract is verified on Basescan, so you can read the source.',
    minutes: 1,
    keywords: 'contracts addresses deployment base sepolia chain id basescan verified hook factory',
    body: (
      <>
        <h2>Base Sepolia (chain ID 84532)</h2>
        <div className="doc-table">
          <table>
            <tbody>
              <tr><td>QorvexHook</td><td><Addr a="0x219D4ddB54b91Ce06617e981CFF5BC7a9A1E7Aa0" /></td></tr>
              <tr><td>Demo vault (WETH/USDC)</td><td><Addr a="0x33896aB47AFd22B818220Dc0A2A2Bfd1Dce89C70" /></td></tr>
              <tr><td>VaultFactory</td><td><Addr a="0xdE73fe578e9f84A0f4214B02bca111FCEA98e8a5" /></td></tr>
              <tr><td>QorvexRegistry</td><td><Addr a="0x184904a8F1557CdbC12CaaaF4Ba053Fe52D15823" /></td></tr>
              <tr><td>PriceGuard</td><td><Addr a="0x0f90b681f35fe9F747c9Ad92B7E1f395aCcd3Fc3" /></td></tr>
              <tr><td>PassportAttester</td><td><Addr a="0xBFd419dFdFC9442cD977b7f2d03E68c42E6cF229" /></td></tr>
              <tr><td>IntentVerifier</td><td><Addr a="0xcF967b7e8E9c46d8DB92f7DB8F78fE53dcB0e865" /></td></tr>
              <tr><td>SentinelModule</td><td><Addr a="0xb5813fdd7BBfFeF05eAd6670609a3E3d8Fd74236" /></td></tr>
              <tr><td>Test WETH</td><td><Addr a="0x949Ac775df848c8aC0E5f18706f4314566903841" /></td></tr>
              <tr><td>Test USDC</td><td><Addr a="0xa7EAA1EBa141d963bB4D01f300167faEb2Dbe046" /></td></tr>
            </tbody>
          </table>
        </div>
        <Callout tone="tip" title="Add the test tokens to your wallet">
          In your wallet, choose “Import token” and paste the Test WETH or Test USDC address above to see your balances.
        </Callout>
      </>
    ),
  },
];

export const GROUPS = ['Getting started', 'Depositors', 'Curators', 'Safety & governance', 'Reference'];
