// Rate plausibility, the same rules as Swift PlausibilityRules.check (ios/HeardYouSayCore/Sources/HYSCore/Plausibility.swift).
// An implausible price becomes an Ask-now card ("?"), never a line. Cases both sides run: shared/fixtures/plausibility.json.
import type { HysConfig, PriceRange } from "./config";
import type { RateUnit } from "./schemas";

export type RateVerdict = { ok: true } | { ok: false; suggestion: number | null };
type Rules = HysConfig["plausibility_rules"];

const words = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim().split(" ").filter(Boolean);
const ENDINGS = ["", "s", "es", "ing", "ed"];

function containsKey(itemWords: string[], key: string[]): boolean {
  for (let i = 0; i + key.length <= itemWords.length; i++) {
    if (key.every((k, j) => ENDINGS.some((e) => itemWords[i + j] === k + e))) return true;
  }
  return false;
}

/** Item keys are words: "paint" applies to "Interior painting". Most words wins, then the longer key, then alphabetical. */
function itemRange(rules: Rules, unit: RateUnit, item: string): PriceRange | undefined {
  const w = words(item);
  let best: { key: string; n: number; range: PriceRange } | undefined;
  for (const [key, perUnit] of Object.entries(rules.items ?? {})) {
    const r = perUnit[unit];
    if (!r) continue;
    const kw = words(key);
    if (kw.length === 0 || !containsKey(w, kw)) continue;
    if (best && (best.n > kw.length || (best.n === kw.length && (best.key.length > key.length || (best.key.length === key.length && best.key < key))))) continue;
    best = { key, n: kw.length, range: r };
  }
  return best?.range;
}

function rangeFor(rules: Rules, unit: RateUnit, item: string): PriceRange {
  return itemRange(rules, unit, item) ?? rules[unit] ?? { min: 0, max: Infinity };
}

const inRange = (r: PriceRange, v: number) => v >= r.min && v <= r.max;

export function checkRate(rules: Rules, line: { price: number; unit: RateUnit; qty: number | null; item: string }): RateVerdict {
  const { price, unit, qty, item } = line;
  const r = rangeFor(rules, unit, item);
  if (!inRange(r, price)) {
    // "eight-fifty a foot" heard as "850 a foot": a per-foot or per-square-foot rate read as cents.
    const guess = Math.round(price) / 100;
    if ((unit === "ft" || unit === "sq ft") && price > r.max && inRange(r, guess)) return { ok: false, suggestion: guess };
    return { ok: false, suggestion: null };
  }
  if (unit !== "lump" && qty != null && price * qty > rangeFor(rules, "lump", item).max) return { ok: false, suggestion: null };
  return { ok: true };
}
