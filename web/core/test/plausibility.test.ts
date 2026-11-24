import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { DEFAULT_CONFIG } from "../src/config";
import { checkRate } from "../src/plausibility";
import { spokenAmounts } from "../src/normalize";
import type { RateUnit } from "../src/schemas";

type Case = { id: string; item: string; unit: RateUnit; price: number; qty: number | null; verdict: "ok" | "implausible"; suggestion: number | null };
const fixture = (name: string) => readFileSync(new URL(`../../../shared/fixtures/${name}`, import.meta.url), "utf8");
const cases = (JSON.parse(fixture("plausibility.json")) as { cases: Case[] }).cases;
const rules = DEFAULT_CONFIG.plausibility_rules;

describe("checkRate — the same cases as Swift PlausibilityRules.check", () => {
  it("has the shared cases", () => expect(cases.length).toBeGreaterThanOrEqual(40));

  it.each(cases.map((c) => [`${c.id} ${c.item} ${c.price}/${c.unit}`, c] as const))("%s", (_n, c) => {
    const want = c.verdict === "ok" ? { ok: true } : { ok: false, suggestion: c.suggestion };
    expect(checkRate(rules, { price: c.price, unit: c.unit, qty: c.qty, item: c.item })).toEqual(want);
  });

  it("an item override tightens the range by keyword, the generic range still applies elsewhere", () => {
    const r = structuredClone(rules);
    r.items.permit = { lump: { min: 0, max: 5000 } };
    expect(checkRate(r, { price: 12600, unit: "lump", qty: null, item: "Permit" })).toEqual({ ok: false, suggestion: null });
    expect(checkRate(r, { price: 12600, unit: "lump", qty: null, item: "vanity" })).toEqual({ ok: true });
  });

  it("rate × quantity above the lump ceiling is flagged", () => {
    expect(checkRate(rules, { price: 140, unit: "sq ft", qty: 9000, item: "tile" })).toEqual({ ok: false, suggestion: null });
  });
});

type GoldLine = { type?: string; item?: string; unit?: string; price?: number | null; qty?: number | null; unclear?: boolean };
const units = new Set(["lump", "sq ft", "ft", "each", "hour"]);

/** Every priced gold line that must pass; returns the ones the rules would flag. */
function flaggedGold(jsonl: string, skip: Set<string> = new Set()) {
  let checked = 0;
  const flagged: string[] = [];
  for (const l of jsonl.split("\n").filter(Boolean)) {
    const row = JSON.parse(l) as { id: string; gold?: GoldLine[] };
    if (skip.has(row.id)) continue;
    for (const g of row.gold ?? []) {
      if ((g.type ?? "line") !== "line" || g.unclear || g.price == null || !units.has(g.unit ?? "lump")) continue;
      checked++;
      const v = checkRate(rules, { price: g.price, unit: (g.unit ?? "lump") as RateUnit, qty: g.qty ?? null, item: g.item ?? "" });
      if (!v.ok) flagged.push(`${row.id} ${g.item} ${g.price}/${g.unit}`);
    }
  }
  return { checked, flagged };
}

describe("must-not-flag — gold prices of the measurement sets pass", () => {
  it.each(["hys1/phrases.jsonl", "hys1/holdout.jsonl"])("%s", (name) => {
    const r = flaggedGold(fixture(name));
    expect(r.checked).toBeGreaterThan(50);
    expect(r.flagged).toEqual([]);
  });

  // Other accepted sets live outside the repo: HYS_EXTRA_GOLD=path1:path2 npx vitest run test/plausibility.test.ts
  // Rows that set unnatural whole-job sums on purpose are skipped with HYS_EXTRA_GOLD_SKIP=id1,id2.
  const extra = (process.env.HYS_EXTRA_GOLD ?? "").split(":").filter(Boolean);
  const skip = new Set((process.env.HYS_EXTRA_GOLD_SKIP ?? "").split(",").filter(Boolean));
  it.runIf(extra.length > 0).each(extra)("extra set %s", (path) => {
    const r = flaggedGold(readFileSync(path, "utf8"), skip);
    console.log(`must-not-flag ${path}: checked ${r.checked}, flagged ${r.flagged.length}`);
    expect(r.flagged).toEqual([]);
  });
});

type GfixCase = { id: string; text: string; amounts: [number, RateUnit | null, "ft" | "sq ft" | null][]; rate: number; item: string; unit: RateUnit; qty: number | null; verdict: "ok" | "implausible"; suggestion: number | null };
const gfix = (JSON.parse(fixture("gfix-rates.json")) as { cases: GfixCase[] }).cases;

describe("GFIX rates — normalizer reads the rate, default rules judge it", () => {
  it("has 75 cases, 35 of them x100 traps", () => {
    expect(gfix.length).toBe(75);
    expect(gfix.filter((c) => c.verdict === "implausible").length).toBe(35);
  });

  it.each(gfix.map((c) => [`${c.id} ${c.text}`, c] as const))("%s", (_n, c) => {
    const got = spokenAmounts(c.text);
    expect(got.map((a) => [a.value, a.unit, a.measure])).toEqual(c.amounts);
    const price = got[c.rate]!.value;
    const want = c.verdict === "ok" ? { ok: true } : { ok: false, suggestion: c.suggestion };
    expect(checkRate(rules, { price, unit: c.unit, qty: c.qty, item: c.item })).toEqual(want);
  });
});
