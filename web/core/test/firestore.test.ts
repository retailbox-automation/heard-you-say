import { describe, expect, it } from "vitest";
import { fromStored, MAX_PAIRS_JSON, MAX_USER_DOCS, planUserWrite, toStored } from "../src/firestore";
import type { CachedComparison } from "../src/cache";

const value: CachedComparison = {
  pairs: [{ item: "permit", a_id: "a4" }],
  model: "gemini-3.5-flash-lite",
  prompt_version: 1,
  created_at: 1764000000000,
  n_rows: 1,
  n_missing: 1,
};

describe("Firestore storage form — the pairing as one capped JSON string, no speech", () => {
  it("round-trips a pairing", () => {
    const stored = toStored(value);
    expect(Object.keys(stored).sort()).toEqual(["created_at", "model", "n_missing", "n_rows", "pairs_json", "prompt_version"]);
    expect(fromStored(stored)).toEqual(value);
  });

  it("refuses a pairing above the size the rules allow", () => {
    const pairs = Array.from({ length: 400 }, (_, i) => ({ item: `item number ${i} with a long name`, a_id: `a-${i}-0000-0000`, b_id: `b-${i}-0000-0000` }));
    expect(() => toStored({ ...value, pairs })).toThrow(/too large/);
    expect(MAX_PAIRS_JSON).toBe(16000);
  });

  it("refuses anything carrying speech", () => {
    expect(() => toStored({ ...value, pairs: [{ item: "x", transcript: "y" } as never] })).toThrow(/transcript/);
  });

  it("a corrupted document reads as a cache miss, not a crash", () => {
    expect(fromStored({ ...toStored(value), pairs_json: "{not json" })).toBeNull();
    expect(fromStored({ ...toStored(value), pairs_json: JSON.stringify({ rows: "x" }) })).toBeNull();
  });
});

describe("users/{uid} writes — paid in the same transaction so the rules can count them", () => {
  const run = { created_at: 1, sentences_on_device: 2, sentences_to_cloud: 0, lines_heard: 1, lines_confirmed: 1, cloud_calls: 0, model: "m", parse_mode: "tools_span" };

  it("a new document pays one step: quota n+1, a receipt naming it, and seq on the document", () => {
    expect(planUserWrite("u1", "runs", "r1", run, null, 4)).toEqual([
      { path: ["users", "u1", "meta", "quota"], data: { n: 5 } },
      { path: ["users", "u1", "seq", "5"], data: { doc: "r1" } },
      { path: ["users", "u1", "runs", "r1"], data: { ...run, seq: 5 } },
    ]);
  });

  it("the first document of a user starts the budget at 1", () => {
    expect(planUserWrite("u1", "comparisons", "k", run, null, null)[0]).toEqual({ path: ["users", "u1", "meta", "quota"], data: { n: 1 } });
  });

  it("an update keeps its step number and costs nothing", () => {
    expect(planUserWrite("u1", "comparisons", "k", run, 3, 9)).toEqual([{ path: ["users", "u1", "comparisons", "k"], data: { ...run, seq: 3 } }]);
  });

  it("past the budget the write is refused before it reaches Firestore", () => {
    expect(MAX_USER_DOCS).toBe(200);
    expect(() => planUserWrite("u1", "runs", "r1", run, null, 200)).toThrow(/200/);
  });

  it("the step number never comes back out of the cache", () => {
    expect(fromStored({ ...toStored(value), seq: 3 } as never)).toEqual(value);
  });
});
