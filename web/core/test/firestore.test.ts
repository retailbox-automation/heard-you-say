import { describe, expect, it } from "vitest";
import { fromStored, MAX_COMPARISON_JSON, toStored } from "../src/firestore";
import type { CachedComparison } from "../src/cache";

const value: CachedComparison = {
  comparison: { label_a: "Bid A", label_b: "Bid B", rows: [{ item: "permit", bid_a: 350, bid_b: null, missing_in: "B" }], total_a: 350, total_b: 0 },
  model: "gemini-3.5-flash-lite",
  prompt_version: 1,
  created_at: 1764000000000,
  n_rows: 1,
  n_missing: 1,
};

describe("Firestore storage form — one capped JSON string, no speech", () => {
  it("round-trips a comparison", () => {
    const stored = toStored(value);
    expect(Object.keys(stored).sort()).toEqual(["comparison_json", "created_at", "model", "n_missing", "n_rows", "prompt_version"]);
    expect(fromStored(stored)).toEqual(value);
  });

  it("refuses a table above the size the rules allow", () => {
    const rows = Array.from({ length: 400 }, (_, i) => ({ item: `item number ${i} with a long name`, bid_a: i, bid_b: i, missing_in: null }));
    expect(() => toStored({ ...value, comparison: { ...value.comparison, rows } })).toThrow(/too large/);
    expect(MAX_COMPARISON_JSON).toBe(16000);
  });

  it("refuses anything carrying speech", () => {
    expect(() => toStored({ ...value, comparison: { ...value.comparison, transcript: "x" } as never })).toThrow(/transcript/);
  });

  it("a corrupted document reads as a cache miss, not a crash", () => {
    expect(fromStored({ ...toStored(value), comparison_json: "{not json" })).toBeNull();
    expect(fromStored({ ...toStored(value), comparison_json: JSON.stringify({ rows: "x" }) })).toBeNull();
  });
});
