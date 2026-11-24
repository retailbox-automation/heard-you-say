// Firestore layer: comparison cache (the pairing of line ids only) and per-walkthrough metadata.
// No speech text is ever written (schemas are strict, assertNoSpeech runs before every write,
// and firestore.rules refuses unknown fields).
import { doc, getDoc, runTransaction, setDoc, type Firestore } from "firebase/firestore";
import { z } from "zod";
import type { CachedComparison, ComparisonCache } from "./cache";
import { assertNoSpeech } from "./payload";
import { Pair, RunMeta } from "./schemas";

/** Firestore stores the pairing as one JSON string so the rules can cap its size (16 000 chars). */
export const MAX_PAIRS_JSON = 16000;

interface StoredComparison extends Omit<CachedComparison, "pairs"> {
  pairs_json: string;
  /** Step number of the per-user budget (users/{uid} documents only). */
  seq?: number;
}

/** Documents one anonymous user may create under users/{uid} (firestore.rules: meta/quota n ≤ 200). */
export const MAX_USER_DOCS = 200;

export interface PlannedWrite {
  path: string[];
  data: Record<string, unknown>;
}

/**
 * The writes one document under users/{uid} needs to pass the rules. Spark has no Cloud Functions, so the
 * rules count: a new document pays one step in the same transaction (quota n → n+1, users/{uid}/seq/{n}
 * naming it, seq == n on the document); an update keeps its step number and costs nothing.
 */
export function planUserWrite(uid: string, coll: "comparisons" | "runs", id: string, data: Record<string, unknown>,
                              existingSeq: number | null, quotaN: number | null): PlannedWrite[] {
  if (existingSeq !== null) return [{ path: ["users", uid, coll, id], data: { ...data, seq: existingSeq } }];
  const n = (quotaN ?? 0) + 1;
  if (n > MAX_USER_DOCS) throw new Error(`this user has used all ${MAX_USER_DOCS} saved documents`);
  return [
    { path: ["users", uid, "meta", "quota"], data: { n } },
    { path: ["users", uid, "seq", String(n)], data: { doc: id } },
    { path: ["users", uid, coll, id], data: { ...data, seq: n } },
  ];
}

async function writeUserDoc(db: Firestore, uid: string, coll: "comparisons" | "runs", id: string, data: Record<string, unknown>) {
  await runTransaction(db, async (tx) => {
    const cur = await tx.get(doc(db, "users", uid, coll, id));
    const quota = await tx.get(doc(db, "users", uid, "meta", "quota"));
    const seq = cur.exists() ? cur.data().seq : null;
    if (cur.exists() && typeof seq !== "number") return; // written before the budget existed: leave it as it is
    const n = quota.exists() ? quota.data().n : null;
    for (const w of planUserWrite(uid, coll, id, data, seq, typeof n === "number" ? n : null)) {
      const [first, ...rest] = w.path;
      tx.set(doc(db, first!, ...rest), w.data);
    }
  });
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
    const { pairs_json: _drop, seq: _seq, ...rest } = d;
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
      await writeUserDoc(db, uid, "comparisons", key, { ...toStored(value) });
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
  await writeUserDoc(db, uid, "runs", runId, { ...m });
}

/** Per-user cache when signed in (anonymous Auth), content-addressed cache otherwise. */
export function comparisonCacheFor(db: Firestore, uid: string | null): ComparisonCache {
  return uid ? firestoreComparisonCache(db) : firestoreContentCache(db);
}
