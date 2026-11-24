import { readFileSync } from "node:fs";
import { assertFails, assertSucceeds, initializeTestEnvironment, type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import { collection, deleteDoc, doc, getDoc, getDocs, setDoc, updateDoc, writeBatch, type Firestore } from "firebase/firestore";
import { afterAll, beforeAll, beforeEach, describe, it } from "vitest";

const KEY = "a".repeat(64);
const RUN = "0b7c2a9e-3f41-4c55-9a1e-6d2f8b0c4e11";

const cacheDoc = (over: Record<string, unknown> = {}) => ({
  pairs_json: JSON.stringify({ pairs: [{ item: "permit", a_id: "a4" }] }),
  model: "gemini-3.5-flash-lite",
  prompt_version: 1,
  created_at: Date.now(),
  n_rows: 1,
  n_missing: 1,
  ...over,
});

const runDoc = (over: Record<string, unknown> = {}) => ({
  created_at: Date.now(),
  sentences_on_device: 214,
  sentences_to_cloud: 3,
  lines_heard: 9,
  lines_confirmed: 7,
  cloud_calls: 2,
  device_ms_p50: 1600,
  model: "gemini-3.5-flash-lite",
  parse_mode: "generable_span",
  ...over,
});

let env: RulesTestEnvironment;

beforeAll(async () => {
  env = await initializeTestEnvironment({
    projectId: "demo-heard-you-say",
    firestore: { rules: readFileSync(new URL("../../../firestore.rules", import.meta.url), "utf8") },
  });
});
afterAll(async () => {
  await env?.cleanup();
});
beforeEach(async () => {
  await env.clearFirestore();
});

const anon = () => env.unauthenticatedContext().firestore();

async function seedCache() {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), "cache", KEY), cacheDoc());
  });
}

describe("cache/{sha256} — content-addressed comparison cache, no Auth", () => {
  it("create with a valid document succeeds", async () => {
    await assertSucceeds(setDoc(doc(anon(), "cache", KEY), cacheDoc()));
  });

  it("get by key succeeds", async () => {
    await seedCache();
    await assertSucceeds(getDoc(doc(anon(), "cache", KEY)));
  });

  it("list is refused", async () => {
    await seedCache();
    await assertFails(getDocs(collection(anon(), "cache")));
  });

  it("update is refused", async () => {
    await seedCache();
    await assertFails(updateDoc(doc(anon(), "cache", KEY), { n_rows: 2 }));
  });

  it("delete is refused", async () => {
    await seedCache();
    await assertFails(deleteDoc(doc(anon(), "cache", KEY)));
  });

  it("an extra field is refused", async () => {
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ note: "hello" })));
  });

  it.each(["text", "transcript", "audio", "sentence_id"])("a speech field '%s' is refused", async (field) => {
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ [field]: "vanity and top, forty-two hundred" })));
  });

  it("a pairing above 16 000 characters is refused, exactly 16 000 is accepted", async () => {
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ pairs_json: "x".repeat(16001) })));
    await assertSucceeds(setDoc(doc(anon(), "cache", "b".repeat(64)), cacheDoc({ pairs_json: "x".repeat(16000) })));
  });

  it("created_at far from the server time is refused", async () => {
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ created_at: Date.now() - 3 * 86400000 })));
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ created_at: Date.now() + 3 * 86400000 })));
  });

  it("a key that is not a sha-256 hex is refused", async () => {
    await assertFails(setDoc(doc(anon(), "cache", "my-key"), cacheDoc()));
  });

  it("wrong types and out-of-range numbers are refused", async () => {
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ n_rows: "1" })));
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ n_rows: 201 })));
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ model: "m".repeat(65) })));
    await assertFails(setDoc(doc(anon(), "cache", KEY), cacheDoc({ pairs_json: { pairs: [] } })));
  });

  it("a missing field is refused", async () => {
    const d = cacheDoc() as Record<string, unknown>;
    delete d.n_missing;
    await assertFails(setDoc(doc(anon(), "cache", KEY), d));
  });
});

describe("runs/{uuid} — write-only counters, no Auth", () => {
  it("create succeeds", async () => {
    await assertSucceeds(setDoc(doc(anon(), "runs", RUN), runDoc()));
  });

  it("read is refused", async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), "runs", RUN), runDoc());
    });
    await assertFails(getDoc(doc(anon(), "runs", RUN)));
    await assertFails(getDocs(collection(anon(), "runs")));
  });

  it("update and delete are refused", async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), "runs", RUN), runDoc());
    });
    await assertFails(updateDoc(doc(anon(), "runs", RUN), { cloud_calls: 3 }));
    await assertFails(deleteDoc(doc(anon(), "runs", RUN)));
  });

  it("extra, speech or badly typed fields are refused", async () => {
    await assertFails(setDoc(doc(anon(), "runs", RUN), runDoc({ note: "x" })));
    await assertFails(setDoc(doc(anon(), "runs", RUN), runDoc({ text: "x" })));
    await assertFails(setDoc(doc(anon(), "runs", RUN), runDoc({ parse_mode: "magic" })));
    await assertFails(setDoc(doc(anon(), "runs", RUN), runDoc({ cloud_calls: -1 })));
    await assertFails(setDoc(doc(anon(), "runs", RUN), runDoc({ sentences_on_device: 100001 })));
  });

  it("an id that is not a uuid is refused", async () => {
    await assertFails(setDoc(doc(anon(), "runs", "run-1"), runDoc()));
  });
});

describe("everything else", () => {
  it("other paths are closed", async () => {
    await assertFails(setDoc(doc(anon(), "notes", "x"), { a: 1 }));
    await assertFails(getDoc(doc(anon(), "notes", "x")));
  });

  it("a signed-out client cannot reach users/*", async () => {
    await assertFails(setDoc(doc(anon(), "users", "alice", "comparisons", KEY), cacheDoc()));
    await assertFails(getDoc(doc(anon(), "users", "alice", "comparisons", KEY)));
  });
});

// Anonymous Auth is enabled in rb-heard-you-say-23ef (2026-11-24, provisionFirebaseApp, no billing).
// A new document under users/{uid} is paid for in the same batch: quota n → n+1 and seq/{n} naming it.
async function paidCreate(db: Firestore, uid: string, coll: "comparisons" | "runs", id: string, data: Record<string, unknown>,
                          opts: { n?: number; seqDoc?: string; seq?: number; extra?: [string, Record<string, unknown>][] } = {}) {
  const n = opts.n ?? 1;
  const b = writeBatch(db);
  b.set(doc(db, "users", uid, "meta", "quota"), { n });
  b.set(doc(db, "users", uid, "seq", String(n)), { doc: opts.seqDoc ?? id });
  b.set(doc(db, "users", uid, coll, id), { ...data, seq: opts.seq ?? n });
  for (const [cid, d] of opts.extra ?? []) b.set(doc(db, "users", uid, coll, cid), d);
  await b.commit();
}

async function seedQuota(uid: string, n: number) {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), "users", uid, "meta", "quota"), { n });
  });
}

describe("users/{uid} — per-user paths with anonymous Auth", () => {
  it("the owner can create a paid comparison and read it", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await assertSucceeds(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc()));
    await assertSucceeds(getDoc(doc(alice, "users", "alice", "comparisons", KEY)));
  });

  it("another user cannot read or write it, nor spend the owner's budget", async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), "users", "alice", "comparisons", KEY), { ...cacheDoc(), seq: 1 });
    });
    const bob = env.authenticatedContext("bob").firestore();
    await assertFails(getDoc(doc(bob, "users", "alice", "comparisons", KEY)));
    await assertFails(paidCreate(bob, "alice", "comparisons", "c".repeat(64), cacheDoc()));
    await assertFails(setDoc(doc(bob, "users", "alice", "meta", "quota"), { n: 1 }));
  });

  it("the owner's documents follow the same schema", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await assertFails(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc({ text: "x" })));
    await assertSucceeds(paidCreate(alice, "alice", "runs", RUN, runDoc()));
    await assertFails(paidCreate(alice, "alice", "runs", "0b7c2a9e-3f41-4c55-9a1e-6d2f8b0c4e12", runDoc({ note: "x" }), { n: 2 }));
    await assertFails(paidCreate(alice, "alice", "runs", "run-1", runDoc(), { n: 2 }));
  });
});

describe("users/{uid} — a document budget the rules can count (Spark: no Cloud Functions)", () => {
  it("a document written without paying is refused", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await assertFails(setDoc(doc(alice, "users", "alice", "comparisons", KEY), { ...cacheDoc(), seq: 1 }));
    await assertFails(setDoc(doc(alice, "users", "alice", "runs", RUN), { ...runDoc(), seq: 1 }));
  });

  it("each step pays for the next number only", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await assertSucceeds(paidCreate(alice, "alice", "runs", RUN, runDoc(), { n: 1 }));
    await assertFails(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc(), { n: 3 }));
    await assertSucceeds(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc(), { n: 2 }));
  });

  it("one step cannot pay for two documents", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    const second = "b".repeat(64);
    await assertFails(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc(), { extra: [[second, { ...cacheDoc(), seq: 1 }]] }));
  });

  it("the receipt must name this document and the document must carry the step number", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await assertFails(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc(), { seqDoc: "b".repeat(64) }));
    await assertFails(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc(), { seq: 7 }));
  });

  it("the budget stops at 200 documents per user", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await seedQuota("alice", 199);
    await assertSucceeds(paidCreate(alice, "alice", "runs", RUN, runDoc(), { n: 200 }));
    await assertFails(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc(), { n: 201 }));
  });

  it("the budget cannot be lowered, reset or skipped", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await seedQuota("alice", 5);
    await assertFails(setDoc(doc(alice, "users", "alice", "meta", "quota"), { n: 4 }));
    await assertFails(setDoc(doc(alice, "users", "alice", "meta", "quota"), { n: 7 }));
    await assertFails(deleteDoc(doc(alice, "users", "alice", "meta", "quota")));
    await assertFails(setDoc(doc(alice, "users", "alice", "meta", "quota"), { n: 6, note: "x" }));
  });

  it("updating an existing document costs nothing but keeps its step number", async () => {
    const alice = env.authenticatedContext("alice").firestore();
    await assertSucceeds(paidCreate(alice, "alice", "comparisons", KEY, cacheDoc()));
    await assertSucceeds(setDoc(doc(alice, "users", "alice", "comparisons", KEY), { ...cacheDoc({ n_rows: 2 }), seq: 1 }));
    await assertFails(setDoc(doc(alice, "users", "alice", "comparisons", KEY), { ...cacheDoc({ n_rows: 3 }), seq: 9 }));
  });
});
