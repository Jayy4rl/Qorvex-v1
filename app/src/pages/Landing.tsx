import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from 'react';
import { Link } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { api } from '../lib/api';
import { Brand } from '../components/Brand';
import { useCountUp, useInView, useReveal, useSpotlight } from '../lib/motion';

/** Stagger delay as a CSS custom property. */
const d = (ms: number) => ({ '--d': `${ms}ms` }) as CSSProperties;

const REPO_URL = 'https://github.com/Jayy4rl/Qorvex-v1';

type Health = { chainId: number; block?: string; vaults?: number };

/** Optional live context from the services API; the page renders fully without it. */
function useLive() {
  const health = useQuery({ queryKey: ['lp-health'], queryFn: () => api<Health>('/health'), retry: false, staleTime: 60_000 });
  const dep = useQuery({ queryKey: ['lp-deployment'], queryFn: () => api<{ hook?: string; chainId: number }>('/deployment'), retry: false, staleTime: 300_000 });
  const chainId = health.data?.chainId ?? dep.data?.chainId;
  const network = chainId === 84532 ? 'Base Sepolia' : chainId === 8453 ? 'Base' : chainId === 31337 ? 'local chain' : undefined;
  const explorer = chainId === 84532 ? 'https://sepolia.basescan.org' : chainId === 8453 ? 'https://basescan.org' : undefined;
  const hookUrl = explorer && dep.data?.hook ? `${explorer}/address/${dep.data.hook}#code` : undefined;
  return { network, hookUrl, vaults: health.data?.vaults };
}

function Icon({ d }: { d: string }) {
  return (
    <span className="icon" aria-hidden="true">
      <svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round">
        <path d={d} />
      </svg>
    </span>
  );
}

const ICONS = {
  shield: 'M12 3l7 3v5c0 4.5-3 8.3-7 10-4-1.7-7-5.5-7-10V6l7-3zM9 12l2 2 4-4',
  key: 'M15 7a4 4 0 1 1-3.9 4.9L4 19v-3h3v-3h3l1.1-1.1A4 4 0 0 1 15 7zM16 8.5h.01',
  chart: 'M4 19h16M6 15l4-4 3 3 5-6M18 8h-3M18 8v3',
  door: 'M5 21V4l9-1v18M14 21h5V7h-5M10.5 12.5v.01',
  eye: 'M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12zM12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z',
  badge: 'M12 15a6 6 0 1 0 0-12 6 6 0 0 0 0 12zM8.5 14l-1.5 7 5-3 5 3-1.5-7',
};

/** Illustrative vault preview: alpha index vs HODL, and the mandate checks an intent must pass. */
function Preview() {
  const vault = [1, 1.004, 0.998, 1.011, 1.019, 1.014, 1.026, 1.031, 1.028, 1.039, 1.042];
  const hodl = [1, 0.996, 0.989, 0.994, 1.001, 0.992, 0.987, 0.995, 0.99, 0.998, 1.0];
  const w = 520;
  const h = 130;
  const lo = 0.975;
  const hi = 1.05;
  const path = (ys: number[]) =>
    ys.map((y, i) => `${i ? 'L' : 'M'}${((i / (ys.length - 1)) * w).toFixed(1)},${(h - ((y - lo) / (hi - lo)) * h).toFixed(1)}`).join(' ');
  const chartRef = useRef<SVGSVGElement>(null);
  const on = useInView(chartRef, 0.4);
  const e = useCountUp(1.042, on, { from: 1, decimals: 3, ms: 1800 });
  const rules: [string, string, string][] = [
    ['RNG', 'Range width', '600 ticks · within 200–2,000'],
    ['FRQ', 'Rebalance frequency', 'last 7h ago · min 4h'],
    ['SZE', 'Liquidity moved', '18% of TVL · max 35%'],
    ['SLP', 'Slippage', '9 bps · max 30 bps'],
    ['PX', 'Price consensus', 'spot ⇄ TWAP ⇄ Data Streams'],
  ];
  return (
    <div className="lp-preview">
      <div className="lp-preview-glow" />
      <div className="lp-preview-grid">
        <div className="card spot" data-reveal="scale" style={d(0)}>
          <div className="lp-preview-head">
            <span className="eyebrow">Alpha ledger</span>
            <span className="badge">Illustrative</span>
          </div>
          <div className="row" style={{ alignItems: 'flex-end', gap: 14 }}>
            <div className="lp-big">{e}</div>
            <div style={{ paddingBottom: 8 }}>
              <div className="mono" style={{ color: 'var(--lime)' }}>+4.2% over HODL</div>
              <div className="muted" style={{ fontSize: 13 }}>alpha index E = vault value ÷ HODL value</div>
            </div>
          </div>
          <svg ref={chartRef} className={`lp-chart${on ? ' on' : ''}`} viewBox={`0 0 ${w} ${h}`} width="100%" height={h} preserveAspectRatio="none" role="img" aria-label="Vault value versus HODL benchmark">
            <defs>
              <linearGradient id="lp-fill" x1="0" x2="0" y1="0" y2="1">
                <stop offset="0" stopColor="#c5f52d" stopOpacity="0.25" />
                <stop offset="1" stopColor="#c5f52d" stopOpacity="0" />
              </linearGradient>
            </defs>
            <path d={`${path(vault)} L${w},${h} L0,${h} Z`} fill="url(#lp-fill)" />
            <path d={path(hodl)} fill="none" stroke="#8c8b80" strokeWidth="1.5" strokeDasharray="4 4" vectorEffect="non-scaling-stroke" />
            <path d={path(vault)} fill="none" stroke="#c5f52d" strokeWidth="2" vectorEffect="non-scaling-stroke" />
          </svg>
          <div className="lp-legend">
            <span><i style={{ background: 'var(--lime)' }} />Vault</span>
            <span><i style={{ background: 'var(--text-3)' }} />HODL benchmark</span>
            <span style={{ marginLeft: 'auto' }}>fees accrue only above the high-water mark</span>
          </div>
        </div>
        <div className="card spot" data-reveal="scale" style={{ ...d(150), '--f': '-3.5s' } as CSSProperties}>
          <div className="lp-preview-head">
            <span className="eyebrow">Signed intent · pre-flight</span>
            <span className="badge ok">5 / 5 pass</span>
          </div>
          <ul className="lp-rules">
            {rules.map(([k, id, meta], i) => (
              <li key={k} data-reveal style={d(350 + i * 110)}>
                <span className="lp-rule-kind">{k}</span>
                <span>
                  <div className="lp-rule-id">{id}</div>
                  <div className="lp-rule-meta">{meta}</div>
                </span>
                <span className="dot ok pulse" style={{ marginLeft: 'auto', animationDelay: `${i * 0.4}s` }} />
              </li>
            ))}
          </ul>
        </div>
      </div>
    </div>
  );
}

const INTEGRATIONS: [string, string][] = [
  ['Uniswap v4', 'hook + vault'],
  ['Chainlink', 'Data Streams'],
  ['Reactive Network', 'automation'],
  ['EAS', 'passports'],
  ['Morpho', 'Vault V2 + Blue'],
  ['UniswapX', 'netting'],
  ['Coinbase', 'Verifications'],
  ['Panoptic', 'hedged class'],
  ['Brevis', 'ZK history'],
  ['Zodiac + Safe', 'Roles policy'],
  ['Gamma · Arrakis', 'migration'],
  ['Base', 'network'],
];

function SectionHead({ eyebrow, title, lead, center }: { eyebrow: string; title: ReactNode; lead?: ReactNode; center?: boolean }) {
  return (
    <div className={`lp-section-head${center ? ' center' : ''}`} data-reveal>
      <span className="eyebrow">{eyebrow}</span>
      <h2 className="lp-section-title">{title}</h2>
      {lead && <p className="lp-lead">{lead}</p>}
    </div>
  );
}

export function Landing() {
  const live = useLive();
  const root = useRef<HTMLDivElement>(null);
  useReveal(root);
  useSpotlight(root);
  const [scrolled, setScrolled] = useState(false);
  useEffect(() => {
    const on = () => setScrolled(window.scrollY > 8);
    on();
    window.addEventListener('scroll', on, { passive: true });
    return () => window.removeEventListener('scroll', on);
  }, []);
  useEffect(() => {
    document.title = 'Qorvex · Curated liquidity on Uniswap v4';
  }, []);

  return (
    <div className="lp" ref={root}>
      <header className={`lp-header${scrolled ? ' scrolled' : ''}`}>
        <div className="container">
          <Brand />
          <nav className="lp-nav" aria-label="Sections">
            <ul>
              <li><a href="#problem">Why Qorvex</a></li>
              <li><a href="#how">How it works</a></li>
              <li><a href="#features">Features</a></li>
              <li><a href="#integrations">Integrations</a></li>
              <li><Link to="/docs">Docs</Link></li>
            </ul>
          </nav>
          <Link to="/explore" className="btn primary">Launch app <span className="arr">→</span></Link>
        </div>
      </header>

      <main>
        <section className="lp-hero">
          <div className="lp-beams" aria-hidden="true" />
          <div className="container">
            <span className="eyebrow rise" style={d(0)}>{live.network ? `Live on ${live.network} · Uniswap v4 hook` : 'Uniswap v4 hook · Built on Base'}</span>
            <h1 className="lp-title rise" style={d(90)}>
              Curated liquidity, <em>enforced</em> by the hook.
            </h1>
            <p className="lp-subtitle rise" style={d(200)}>
              Pro curators manage your liquidity. The hook enforces their rules, they only earn when they beat holding, and you always exit first.
            </p>
            <div className="lp-ctas rise" style={d(300)}>
              <Link to="/explore" className="btn primary lg">Explore vaults <span className="arr">→</span></Link>
              <Link to="/curator" className="btn lg">Become a curator</Link>
            </div>
            <dl className="lp-stats rise" style={d(420)}>
              <div><dd>0%</dd><dt>management fees</dt></div>
              <div><dd>3-way</dd><dt>price check on every move</dt></div>
              <div><dd>No hot keys</dd><dt>curators sign from cold storage</dt></div>
              <div><dd>Exit first</dd><dt>depositors before curators</dt></div>
            </dl>
            <Preview />
          </div>
        </section>

        <section className="lp-section" id="problem">
          <div className="container">
            <SectionHead
              eyebrow="The problem"
              title={<>Most LP vaults pay for <em>luck</em> and ask for trust.</>}
            />
            <div className="lp-problems">
              <article className="card lp-problem spot" data-reveal style={d(0)}>
                <div className="was">Paid for beta</div>
                <h3>Fees on luck</h3>
                <p>A rising market makes every manager look good.</p>
                <div className="now">Fees only on returns that beat holding.</div>
              </article>
              <article className="card lp-problem spot" data-reveal style={d(110)}>
                <div className="was">Trust the operator</div>
                <h3>Rules on paper</h3>
                <p>Hot keys with broad powers, and mandates nobody can check.</p>
                <div className="now">Rules enforced by the hook. No hot keys.</div>
              </article>
              <article className="card lp-problem spot" data-reveal style={d(220)}>
                <div className="was">Stuck at the exit</div>
                <h3>Fragile exits</h3>
                <p>Withdrawals freeze when an oracle or keeper fails.</p>
                <div className="now">Exits need no oracle or keeper.</div>
              </article>
            </div>
          </div>
        </section>

        <section className="lp-section" id="how">
          <div className="container">
            <SectionHead eyebrow="How it works" title={<>From mandate to payout, <em>verifiable</em> at every step.</>} />
            <ol className="lp-steps">
              <li data-reveal style={d(0)}>
                <h3>Publish</h3>
                <p>The curator sets the rules: range, frequency, slippage, fee and bond.</p>
                <div className="who">Curator</div>
              </li>
              <li data-reveal style={d(90)}>
                <h3>Deposit</h3>
                <p>Add tokens, zap one, or migrate an existing position.</p>
                <div className="who">Depositor</div>
              </li>
              <li data-reveal style={d(180)}>
                <h3>Intend</h3>
                <p>The curator signs a rebalance from a cold key.</p>
                <div className="who">Curator</div>
              </li>
              <li data-reveal style={d(270)}>
                <h3>Execute</h3>
                <p>Anyone submits it. The vault checks every rule first.</p>
                <div className="who">Anyone</div>
              </li>
              <li data-reveal style={d(360)}>
                <h3>Checkpoint</h3>
                <p>Alpha is measured, fees paid, and the record goes on-chain.</p>
                <div className="who">Automatic</div>
              </li>
            </ol>
          </div>
        </section>

        <section className="lp-section" id="features">
          <div className="container">
            <SectionHead
              eyebrow="Features"
              title={<>Every safeguard, <em>on-chain</em>.</>}
              lead="Code, not promises."
            />
            <div className="lp-features">
              <article className="card lp-feature spot" data-reveal style={d(0)}>
                <Icon d={ICONS.shield} />
                <h3>Hook-enforced mandates</h3>
                <p>Every move is checked against the vault’s rules.</p>
              </article>
              <article className="card lp-feature spot" data-reveal style={d(80)}>
                <Icon d={ICONS.key} />
                <h3>Signed intents</h3>
                <p>Curators sign, anyone executes. No hot keys, no replays.</p>
              </article>
              <article className="card lp-feature spot" data-reveal style={d(160)}>
                <Icon d={ICONS.chart} />
                <h3>Alpha-only fees</h3>
                <p>Curators earn only on what beats holding.</p>
              </article>
              <article className="card lp-feature spot" data-reveal style={d(240)}>
                <Icon d={ICONS.door} />
                <h3>Exit parity</h3>
                <p>Depositors always leave before curator capital.</p>
              </article>
              <article className="card lp-feature spot" data-reveal style={d(320)}>
                <Icon d={ICONS.eye} />
                <h3>Three-way price guard</h3>
                <p>Pool price, TWAP and Chainlink must agree.</p>
              </article>
              <article className="card lp-feature spot" data-reveal style={d(400)}>
                <Icon d={ICONS.badge} />
                <h3>Portable passports</h3>
                <p>Every curator’s record lives on-chain, readable by anyone.</p>
              </article>
            </div>
          </div>
        </section>

        <section className="lp-section" id="integrations">
          <div className="container">
            <SectionHead
              center
              eyebrow="Integrations"
              title={<>Built with the protocols <em>you already use</em>.</>}
            />
            <div data-reveal="fade">
              {[INTEGRATIONS.slice(0, 6), INTEGRATIONS.slice(6)].map((row, r) => (
                <div key={r} className={`lp-marquee${r ? ' rev' : ''}`}>
                  <div className="lp-marquee-track">
                    {[0, 1, 2, 3].map((copy) =>
                      row.map(([n, sub]) => (
                        <span key={`${copy}-${n}`} className="lp-chip" aria-hidden={copy > 0 ? 'true' : undefined}>
                          {n} <small>{sub}</small>
                        </span>
                      )),
                    )}
                  </div>
                </div>
              ))}
            </div>
          </div>
        </section>

        <section className="lp-section" id="roles">
          <div className="container">
            <SectionHead eyebrow="Who it’s for" title={<>One protocol, <em>three</em> ways in.</>} />
            <div className="lp-roles">
              <article className="card lp-role spot" data-reveal style={d(0)}>
                <span className="eyebrow">Depositors</span>
                <h3>Earn from skill, not luck</h3>
                <ul>
                  <li>Compare vaults by alpha over HODL</li>
                  <li>Pick your risk with share classes</li>
                  <li>Borrow against your shares</li>
                </ul>
                <Link to="/explore" className="btn primary">Explore vaults <span className="arr">→</span></Link>
              </article>
              <article className="card lp-role spot" data-reveal style={d(110)}>
                <span className="eyebrow">Curators</span>
                <h3>Run capital without a hot key</h3>
                <ul>
                  <li>Publish a mandate, sign from cold storage</li>
                  <li>Build a portable track record</li>
                </ul>
                <Link to="/curator" className="btn">Open curator console</Link>
              </article>
              <article className="card lp-role spot" data-reveal style={d(220)}>
                <span className="eyebrow">Allocators</span>
                <h3>Route capital by passport</h3>
                <ul>
                  <li>Allocate through Morpho Vault V2</li>
                  <li>Filter curators by passport tier</li>
                </ul>
                <Link to="/allocator" className="btn">Open allocator view</Link>
              </article>
            </div>
          </div>
        </section>

        <section className="lp-cta">
          <div className="container">
            <div className="card" data-reveal="scale">
              <span className="eyebrow">{live.network ? `Live on ${live.network}` : 'Open source · MIT'}</span>
              <h2 className="lp-section-title" style={{ maxWidth: 760, margin: '16px auto 0' }}>
                Liquidity management you can <em>verify</em>.
              </h2>
              <p className="lp-lead" style={{ margin: '18px auto 0' }}>
                Read the rules. Watch every move get checked.
              </p>
              <div className="lp-ctas">
                <Link to="/explore" className="btn primary lg">Launch app <span className="arr">→</span></Link>
                <Link to="/docs" className="btn lg">Read the docs</Link>
              </div>
            </div>
          </div>
        </section>
      </main>

      <footer className="lp-footer">
        <div className="container">
          <div className="lp-footer-grid">
            <div>
              <Brand />
              <p>Curated liquidity on Uniswap v4, enforced on-chain.</p>
            </div>
            <div>
              <h2>Depositors</h2>
              <ul>
                <li><Link to="/explore">Explore vaults</Link></li>
                <li><Link to="/portfolio">Portfolio</Link></li>
                <li><Link to="/migrate">Migrate a position</Link></li>
                <li><Link to="/lend">Borrow against shares</Link></li>
              </ul>
            </div>
            <div>
              <h2>Curators &amp; risk</h2>
              <ul>
                <li><Link to="/curator">Curator console</Link></li>
                <li><Link to="/records">Track records</Link></li>
                <li><Link to="/sentinel">Sentinel</Link></li>
                <li><Link to="/governance">Governance</Link></li>
              </ul>
            </div>
            <div>
              <h2>Learn</h2>
              <ul>
                <li><Link to="/docs">Documentation</Link></li>
                <li><Link to="/docs/quick-start">Quick start</Link></li>
                <li><Link to="/docs/faq">FAQ</Link></li>
                <li><a href={REPO_URL} target="_blank" rel="noreferrer">GitHub</a></li>
                {live.hookUrl && <li><a href={live.hookUrl} target="_blank" rel="noreferrer">Verified hook</a></li>}
              </ul>
            </div>
          </div>
          <div className="lp-footer-base">
            <span>© 2026 Qorvex · MIT licensed · Not audited: testnet only</span>
            <span className="mono">Built for the Uniswap Hook Incubator (UHI11)</span>
          </div>
        </div>
      </footer>
    </div>
  );
}
