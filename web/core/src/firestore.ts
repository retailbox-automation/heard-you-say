// Firestore layer: comparison cache (the pairing of line ids only) and per-walkthrough metadata.
// No speech text is ever written (schemas are strict, assertNoSpeech runs before every write,
// and firestore.rules refuses unknown fields).
import { doc, getDoc, setDoc, type Firestore } from "firebase/firestore";
import { z } from "zod";
import type { CachedComparison, ComparisonCache } from "./cache";
import { assertNoSpeech } from "./payload";
import { Pair, RunMeta } from "./schemas";

/** Firestore stores the pairing as one JSON string so the rules can cap its size (16 000 chars). */
export const MAX_PAIRS_JSON = 16000;

interface StoredComparison extends Omit<CachedComparison, "pairs"> {
  pairs_json: string;
}

export function toStored(value: CachedComparison): StoredComparison {
  assertNoSpeech(value);
  const { pairs, ...rest } = value;
  const pairs_json = JSON.stringify({ pairs: pairs.map((p) => Pair.parse(p)) });
  if (pairs_json.length > MAX_PAIRS_JSON) throw new Error(`pairing too large to cache (${pairs_json.length} chars)`);
  return { ...rest, pairs_json };
}

export function fromStored(d: StoredComparison): CachedComparison | null {
  try {
    const parsed = z.object({ pairs: z.array(Pair) }).safeParse(JSON.parse(d.pairs_json));
    if (!parsed.success) return null;
    const { pairs_json: _drop, ...rest } = d;
    return { ...rest, pairs: parsed.data.pairs };
  } catch {
    return null;
  }
}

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
