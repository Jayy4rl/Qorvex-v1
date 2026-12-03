import { useEffect, useMemo, useRef, useState } from 'react';
import { Link, NavLink, useParams } from 'react-router-dom';
import { Brand } from '../components/Brand';
import { DOCS, GROUPS, type Doc } from '../docs/content';
import { useSpotlight } from '../lib/motion';

const slugify = (t: string) => t.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/(^-|-$)/g, '');

function Sidebar({ query, setQuery, onPick }: { query: string; setQuery: (q: string) => void; onPick?: () => void }) {
  const q = query.trim().toLowerCase();
  const hits = useMemo(
    () => (q ? DOCS.filter((d) => `${d.title} ${d.lead} ${d.keywords} ${d.group}`.toLowerCase().includes(q)) : []),
    [q],
  );
  return (
    <div className="docs-side-inner">
      <label className="docs-search">
        <span className="sr-only">Search the docs</span>
        <svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" strokeWidth="1.8" aria-hidden="true">
          <circle cx="11" cy="11" r="7" />
          <path d="M20 20l-3.5-3.5" />
        </svg>
        <input value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Search the docs" />
        {query && (
          <button type="button" onClick={() => setQuery('')} aria-label="Clear search">
            ×
          </button>
        )}
      </label>
      {q ? (
        <nav aria-label="Search results" className="docs-nav">
          <div className="nav-h">{hits.length ? `${hits.length} result${hits.length > 1 ? 's' : ''}` : 'No results'}</div>
          {hits.map((d) => (
            <NavLink key={d.slug} to={`/docs/${d.slug}`} onClick={onPick}>
              <span>{d.title}</span>
              <small>{d.group}</small>
            </NavLink>
          ))}
          {!hits.length && <p className="muted docs-noresult">Try “withdraw”, “fees” or “wallet”.</p>}
        </nav>
      ) : (
        <nav aria-label="Documentation" className="docs-nav">
          {GROUPS.map((g) => (
            <div key={g}>
              <div className="nav-h">{g}</div>
              {DOCS.filter((d) => d.group === g).map((d) => (
                <NavLink key={d.slug} to={`/docs/${d.slug}`} onClick={onPick}>
                  <span>{d.title}</span>
                </NavLink>
              ))}
            </div>
          ))}
        </nav>
      )}
    </div>
  );
}

/** "On this page": the article's h2s, with the one in view highlighted. */
function useToc(article: React.RefObject<HTMLElement | null>, key: string) {
  const [items, setItems] = useState<{ id: string; text: string }[]>([]);
  const [active, setActive] = useState<string>('');
  useEffect(() => {
    const el = article.current;
    if (!el) return;
    const hs = Array.from(el.querySelectorAll('h2'));
    hs.forEach((h) => (h.id = h.id || slugify(h.textContent ?? '')));
    setItems(hs.map((h) => ({ id: h.id, text: h.textContent ?? '' })));
    setActive(hs[0]?.id ?? '');
    if (typeof IntersectionObserver === 'undefined') return;
    const io = new IntersectionObserver(
      (entries) => {
        const visible = entries.filter((e) => e.isIntersecting).sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top);
        if (visible[0]) setActive(visible[0].target.id);
      },
      { rootMargin: '-80px 0px -65% 0px' },
    );
    hs.forEach((h) => io.observe(h));
    return () => io.disconnect();
  }, [article, key]);
  return { items, active };
}

export function Docs() {
  const { slug = 'welcome' } = useParams();
  const idx = DOCS.findIndex((d) => d.slug === slug);
  const doc: Doc | undefined = DOCS[idx];
  const [query, setQuery] = useState('');
  const [menu, setMenu] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  const article = useRef<HTMLElement>(null);
  useSpotlight(root);
  const toc = useToc(article, slug);

  useEffect(() => {
    document.title = doc ? `${doc.title} · Qorvex docs` : 'Qorvex docs';
    if (!window.location.hash) window.scrollTo({ top: 0 });
    setMenu(false);
  }, [slug, doc]);

  const prev = idx > 0 ? DOCS[idx - 1] : undefined;
  const next = idx >= 0 && idx < DOCS.length - 1 ? DOCS[idx + 1] : undefined;

  return (
    <div className="lp docs" ref={root}>
      <header className="lp-header scrolled">
        <div className="container docs-header">
          <div className="row" style={{ gap: 14 }}>
            <Brand />
            <span className="docs-badge">Docs</span>
          </div>
          <nav className="lp-nav" aria-label="Site">
            <ul>
              <li><Link to="/">Product</Link></li>
              <li><Link to="/docs/quick-start">Quick start</Link></li>
              <li><Link to="/docs/faq">FAQ</Link></li>
            </ul>
          </nav>
          <div className="row" style={{ gap: 8 }}>
            <button type="button" className="btn sm docs-menu-btn" onClick={() => setMenu(!menu)} aria-expanded={menu}>
              {menu ? 'Close' : 'Browse docs'}
            </button>
            <Link to="/explore" className="btn primary">
              Launch app <span className="arr">→</span>
            </Link>
          </div>
        </div>
      </header>

      <div className="container docs-grid">
        <aside className={`docs-side${menu ? ' open' : ''}`}>
          <Sidebar query={query} setQuery={setQuery} onPick={() => setMenu(false)} />
        </aside>

        <main className="docs-main">
          {doc ? (
            <article key={doc.slug} ref={article} className="docs-article page-in">
              <div className="docs-crumbs">
                <Link to="/docs">Docs</Link> <span>/</span> <span>{doc.group}</span>
              </div>
              <h1 className="docs-title">{doc.title}</h1>
              <p className="docs-lead">{doc.lead}</p>
              <div className="docs-meta">
                <span className="eyebrow">{doc.minutes} min read</span>
              </div>
              <div className="docs-body">{doc.body}</div>

              <nav className="docs-pager" aria-label="Previous and next">
                {prev ? (
                  <Link to={`/docs/${prev.slug}`} className="docs-pager-link spot">
                    <small>← Previous</small>
                    <span>{prev.title}</span>
                  </Link>
                ) : (
                  <span />
                )}
                {next && (
                  <Link to={`/docs/${next.slug}`} className="docs-pager-link spot next">
                    <small>Next →</small>
                    <span>{next.title}</span>
                  </Link>
                )}
              </nav>
              <div className="docs-help">
                Still stuck? Check the <Link to="/docs/faq">FAQ</Link> or the <Link to="/docs/glossary">glossary</Link>.
              </div>
            </article>
          ) : (
            <article className="docs-article page-in">
              <h1 className="docs-title">Page not found</h1>
              <p className="docs-lead">We couldn’t find that page. Try searching, or start from one of these:</p>
              <div className="row">
                <Link to="/docs/welcome" className="btn">Welcome</Link>
                <Link to="/docs/quick-start" className="btn primary">Quick start</Link>
              </div>
            </article>
          )}
        </main>

        <aside className="docs-toc" aria-label="On this page">
          {toc.items.length > 0 && (
            <>
              <div className="nav-h">On this page</div>
              {toc.items.map((t) => (
                <a key={t.id} href={`#${t.id}`} className={toc.active === t.id ? 'on' : ''}>
                  {t.text}
                </a>
              ))}
            </>
          )}
        </aside>
      </div>
    </div>
  );
}
