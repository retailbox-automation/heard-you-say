import type { CloudBid, Pair } from "./schemas";

/**
 * What we keep per comparison: only the pairing of line ids and metadata. The table is rebuilt from the two
 * bids on every read, so a cached entry can never carry an amount of its own. No speech text at this layer.
 */
export interface CachedComparison {
  pairs: Pair[];
  model: string;
  prompt_version: number;
  created_at: number;
  n_rows: number;
  n_missing: number;
}

export interface ComparisonCache {
  get(uid: string, key: string): Promise<CachedComparison | null>;
  set(uid: string, key: string, value: CachedComparison): Promise<void>;
}

/** In-memory cache for tests and the offline sample replay. */
export class MemoryCache implements ComparisonCache {
  readonly entries = new Map<string, CachedComparison>();
  async get(uid: string, key: string) {
    return this.entries.get(`${uid}/${key}`) ?? null;
  }
  async set(uid: string, key: string, value: CachedComparison) {
    this.entries.set(`${uid}/${key}`, value);
  }
}

function canonical(v: unknown): unknown {
  if (Array.isArray(v)) return v.map(canonical);
  if (v && typeof v === "object") {
    return Object.fromEntries(
      Object.entries(v)
        .filter(([, x]) => x !== undefined)
        .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
        .map(([k, x]) => [k, canonical(x)]),
    );
  }
  return v;
}

const sortLines = (b: CloudBid) => ({ ...b, lines: [...b.lines].sort((x, y) => (x.id < y.id ? -1 : x.id > y.id ? 1 : 0)) });

/** sha-256 of the two bids (line order ignored), the model name and the prompt version. */
export async function cacheKey(a: CloudBid, b: CloudBid, model: string, promptVersion = 1): Promise<string> {
  const data = new TextEncoder().encode(JSON.stringify(canonical({ a: sortLines(a), b: sortLines(b), model, promptVersion })));
  const digest = await globalThis.crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(digest)].map((x) => x.toString(16).padStart(2, "0")).join("");
}
