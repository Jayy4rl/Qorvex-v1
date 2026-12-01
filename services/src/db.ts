import { DatabaseSync } from 'node:sqlite';

/** SQLite store for indexed events, relayed intents and alerts (node:sqlite, no native deps). */
export function openDb(path: string) {
  const db = new DatabaseSync(path);
  db.exec(`
    PRAGMA journal_mode = WAL;
    CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
    CREATE TABLE IF NOT EXISTS vaults (
      address TEXT PRIMARY KEY, pool_id TEXT, curator TEXT, curator_key TEXT, sentinel TEXT, fee_bps INTEGER,
      created_block INTEGER, created_at INTEGER
    );
    CREATE TABLE IF NOT EXISTS events (
      id TEXT PRIMARY KEY, block INTEGER, ts INTEGER, tx TEXT, log_index INTEGER, address TEXT, name TEXT, args TEXT
    );
    CREATE INDEX IF NOT EXISTS events_addr ON events(address, block);
    CREATE INDEX IF NOT EXISTS events_name ON events(name);
    CREATE TABLE IF NOT EXISTS intents (
      digest TEXT PRIMARY KEY, vault TEXT, nonce TEXT, intent TEXT, signature TEXT, status TEXT, reason TEXT,
      submitted_tx TEXT, created_at INTEGER, updated_at INTEGER
    );
    CREATE INDEX IF NOT EXISTS intents_vault ON intents(vault, status);
    CREATE TABLE IF NOT EXISTS prices (pool_id TEXT, block INTEGER, ts INTEGER, tick INTEGER, sqrt_price TEXT, amount0 TEXT, amount1 TEXT);
    CREATE INDEX IF NOT EXISTS prices_pool ON prices(pool_id, ts);
    CREATE TABLE IF NOT EXISTS alerts (id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER, vault TEXT, severity TEXT, kind TEXT, message TEXT);
  `);
  return db;
}

export type Db = ReturnType<typeof openDb>;

export function getMeta(db: Db, k: string): string | undefined {
  const row = db.prepare('SELECT v FROM meta WHERE k = ?').get(k) as { v: string } | undefined;
  return row?.v;
}

export function setMeta(db: Db, k: string, v: string) {
  db.prepare('INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v').run(k, v);
}

/** JSON with bigint support. */
export const toJson = (x: unknown) => JSON.stringify(x, (_, v) => (typeof v === 'bigint' ? v.toString() : v));
