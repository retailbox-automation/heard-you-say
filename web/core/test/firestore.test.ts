import { describe, expect, it } from "vitest";
import { fromStored, MAX_PAIRS_JSON, toStored } from "../src/firestore";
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
