import { describe, expect, it } from "vitest";
import { compareBids, COMPARE_PROMPT_VERSION } from "../src/compare";
import { MemoryCache } from "../src/cache";
import { bidA, bidB, ScriptedModel } from "./helpers";

const goodPairs = {
  pairs: [
    { item: "vanity", a_id: "a1", b_id: "b1" },
    { item: "tile", a_id: "a2", b_id: "b2" },
    { item: "demo", a_id: "a3", b_id: "b3" },
    { item: "permit", a_id: "a4" },
    { item: "toilet", a_id: "a5", b_id: "b4" },
    { item: "glass shower door", b_id: "b5" },
  ],
};

describe("compareBids — the cloud model only matches line ids; every number comes from the bids", () => {
  it("builds rows with prices taken from the bids, not from the model", async () => {
    const model = new ScriptedModel("gemini-3.5-flash-lite", [goodPairs]);
    const r = await compareBids(bidA, bidB, { model });
    expect(r.source).toBe("in_cloud");
    expect(r.comparison.rows).toEqual([
      { item: "vanity", bid_a: 4200, bid_b: 3900, missing_in: null },
      { item: "tile", bid_a: 1062.5, bid_b: 1190, missing_in: null },
      { item: "demo", bid_a: 1800, bid_b: 1500, missing_in: null },
      { item: "permit", bid_a: 350, bid_b: null, missing_in: "B" },
      { item: "toilet", bid_a: 650, bid_b: 600, missing_in: null },
      { item: "glass shower door", bid_a: null, bid_b: 1100, missing_in: "A" },
    ]);
    expect(r.comparison.total_a).toBe(8062.5);
    expect(r.comparison.total_b).toBe(8290);
    expect(r.problems).toEqual([]);
  });

  it("sends item names and units to the model, but no prices and no sentence text", async () => {
    const model = new ScriptedModel("m", [goodPairs]);
    await compareBids(bidA, bidB, { model });
    const sent = model.prompts[0]!.prompt;
    expect(sent).toContain("vanity and top");
    expect(sent).not.toMatch(/4200|4,200|1062|sentence/);
  });

  it("ignores invented ids and double use, and still lists every line once", async () => {
    const model = new ScriptedModel("m", [
      {
        pairs: [
          { item: "vanity", a_id: "a1", b_id: "b1" },
          { item: "vanity again", a_id: "a1", b_id: "zz" },
          { item: "made up", a_id: "nope" },
        ],
      },
    ]);
    const r = await compareBids(bidA, bidB, { model });
    const items = r.comparison.rows.map((x) => x.item);
    expect(items[0]).toBe("vanity");
    expect(r.comparison.rows).toHaveLength(1 + 4 + 4); // matched pair + 4 leftover A + 4 leftover B
    expect(r.problems).toEqual(expect.arrayContaining(["a_id a1 used twice", "unknown b_id zz", "unknown a_id nope"]));
  });

  it("a model failure is reported, not hidden behind an empty comparison", async () => {
    const model = new ScriptedModel("m", [new Error("429 RESOURCE_EXHAUSTED")]);
    await expect(compareBids(bidA, bidB, { model })).rejects.toThrow(/429/);
  });

  it("second call with the same bids is served from the cache without a model call", async () => {
    const cache = new MemoryCache();
    const model = new ScriptedModel("m", [goodPairs]);
    const first = await compareBids(bidA, bidB, { model, cache, uid: "u1" });
    const second = await compareBids(bidA, bidB, { model, cache, uid: "u1" });
    expect(first.source).toBe("in_cloud");
    expect(second.source).toBe("cache");
    expect(second.comparison).toEqual(first.comparison);
    expect(model.prompts).toHaveLength(1);
    const stored = [...cache.entries.values()][0]!;
    expect(stored.prompt_version).toBe(COMPARE_PROMPT_VERSION);
    expect(stored.n_missing).toBe(2);
    expect(stored.pairs).toHaveLength(6);
    expect(JSON.stringify(stored)).not.toMatch(/4200|bid_a/); // only the pairing is cached, amounts come from the bids
  });

  it("a different uid does not read another user's cached comparison", async () => {
    const cache = new MemoryCache();
    const model = new ScriptedModel("m", [goodPairs, goodPairs]);
    await compareBids(bidA, bidB, { model, cache, uid: "u1" });
    const other = await compareBids(bidA, bidB, { model, cache, uid: "u2" });
    expect(other.source).toBe("in_cloud");
  });

  it("a cached pairing that points at unknown lines is ignored and recomputed", async () => {
    const cache = new MemoryCache();
    const model = new ScriptedModel("m", [goodPairs, goodPairs]);
    await compareBids(bidA, bidB, { model, cache, uid: "u1" });
    const [k, v] = [...cache.entries.entries()][0]!;
    cache.entries.set(k, { ...v, pairs: [{ item: "vanity", a_id: "zz", b_id: "b1" }] });
    const r = await compareBids(bidA, bidB, { model, cache, uid: "u1" });
    expect(r.source).toBe("in_cloud");
    expect(r.problems).toContain("cached pairing did not match the bids");
  });

  it("an empty model answer is reported and not cached", async () => {
    const cache = new MemoryCache();
    const r = await compareBids(bidA, bidB, { model: new ScriptedModel("m", [{ pairs: [] }]), cache, uid: "u1" });
    expect(r.problems).toContain("model matched no lines");
    expect(cache.entries.size).toBe(0);
  });

  it("an answer the code had to correct is not cached", async () => {
    const cache = new MemoryCache();
    await compareBids(bidA, bidB, { model: new ScriptedModel("m", [{ pairs: [{ item: "x", a_id: "nope" }, ...goodPairs.pairs] }]), cache, uid: "u1" });
    expect(cache.entries.size).toBe(0);
  });

  it("counts rate lines without a quantity, so totals are not read as complete", async () => {
    const b = { ...bidB, lines: [...bidB.lines, { id: "b6", item: "baseboard", unit: "ft" as const, price: 3 }] };
    const r = await compareBids(bidA, b, { model: new ScriptedModel("m", [goodPairs]) });
    expect(r.comparison.unpriced_a).toBe(0);
    expect(r.comparison.unpriced_b).toBe(1);
  });

  it("a cache that refuses the write does not lose the comparison", async () => {
    const cache = { get: async () => null, set: async () => { throw new Error("permission-denied"); } };
    const r = await compareBids(bidA, bidB, { model: new ScriptedModel("m", [goodPairs]), cache, uid: "u1" });
    expect(r.comparison.rows).toHaveLength(6);
    expect(r.problems).toContain("cache write failed: permission-denied");
  });
});

