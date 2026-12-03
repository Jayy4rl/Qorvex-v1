import { Link } from 'react-router-dom';

/** The Qorvex mark: a lime tile with a "Q" stroke. Same drawing as the favicon. */
export function LogoMark({ size = 30 }: { size?: number }) {
  return (
    <span className="logo-mark" style={{ width: size, height: size }} aria-hidden="true">
      <svg viewBox="0 0 32 32" width={size * 0.8} height={size * 0.8}>
        <path d="M9.5 16a6.5 6.5 0 1 1 10.8 4.9L23.5 24.5" stroke="currentColor" strokeWidth="3" fill="none" strokeLinecap="round" />
      </svg>
    </span>
  );
}

export function Brand({ to = '/' }: { to?: string }) {
  return (
    <Link to={to} className="brand" aria-label="Qorvex home">
      <LogoMark /> Qorvex
    </Link>
  );
}
