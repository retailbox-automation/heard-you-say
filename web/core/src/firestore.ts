// Firestore layer: comparison cache and per-walkthrough metadata, both under users/{uid}/.
// No speech text is ever written (schemas are strict, assertNoSpeech runs before every write,
// and firestore.rules refuses unknown fields).
import { doc, getDoc, setDoc, type Firestore } from "firebase/firestore";
import type { CachedComparison, ComparisonCache } from "./cache";

/** Firestore stores the table as one JSON string so the rules can cap its size (16 000 chars). */
export const MAX_COMPARISON_JSON = 16000;

interface StoredComparison extends Omit<CachedComparison, "comparison"> {
  comparison_json: string;
}

export function toStored(value: CachedComparison): StoredComparison {
  assertNoSpeech(value);
  const { comparison, ...rest } = value;
  const comparison_json = JSON.stringify(comparison);
  if (comparison_json.length > MAX_COMPARISON_JSON) throw new Error(`comparison too large to cache (${comparison_json.length} chars)`);
  return { ...rest, comparison_json };
}

export function fromStored(d: StoredComparison): CachedComparison | null {
  try {
    const parsed = Comparison.safeParse(JSON.parse(d.comparison_json));
    if (!parsed.success) return null;
    const { comparison_json: _drop, ...rest } = d;
    return { ...rest, comparison: parsed.data };
  } catch {
    return null;
  }
}
import { assertNoSpeech } from "./payload";
import { Comparison, RunMeta } from "./schemas";

/** Per-user cache under users/{uid} (needs anonymous Firebase Auth). */
export function firestoreComparisonCache(db: Firestore): ComparisonCache {
  return {
    async get(uid, key) {
      const snap = await getDoc(doc(db, "users", uid, "comparisons", key));
      return snap.exists() ? fromStored(snap.data() as StoredComparison) : null;
    },
    async set(uid, key, value) {
      await setDoc(doc(db, "users", uid, "comparisons", key), toStored(value));
    },
  };
}

/** Content-addressed cache (no Auth needed): cache/{sha256 of both bids}. `uid` is ignored by design. */
export function firestoreContentCache(db: Firestore): ComparisonCache {
  return {
    async get(_uid, key) {
      const snap = await getDoc(doc(db, "cache", key));
      return snap.exists() ? fromStored(snap.data() as StoredComparison) : null;
    },
    async set(_uid, key, value) {
      await setDoc(doc(db, "cache", key), toStored(value));
    },
  };
}

/** Write-only counters for one walkthrough (no Auth needed): runs/{uuid}. */
export async function writeAnonymousRunMeta(db: Firestore, runId: string, meta: RunMeta): Promise<void> {
  const m = RunMeta.parse(meta);
  assertNoSpeech(m);
  await setDoc(doc(db, "runs", runId), m);
}

export async function writeRunMeta(db: Firestore, uid: string, runId: string, meta: RunMeta): Promise<void> {
  const m = RunMeta.parse(meta);
  assertNoSpeech(m);
  await setDoc(doc(db, "users", uid, "runs", runId), m);
}

/** Per-user cache when signed in (anonymous Auth), content-addressed cache otherwise. */
export function comparisonCacheFor(db: Firestore, uid: string | null): ComparisonCache {
  return uid ? firestoreComparisonCache(db) : firestoreContentCache(db);
}
