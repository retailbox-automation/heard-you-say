// Evening comparison of two bids, ONLY_IN_CLOUD. The model sees item names and units, never prices or
// speech; it only says which line of bid A matches which line of bid B. Every amount is filled in by code.
import { Schema } from "firebase/ai";
import { cacheKey, type ComparisonCache } from "./cache";
import type { JsonModel } from "./model";
import { assertNoSpeech } from "./payload";
import { CloudBid, Comparison, type CloudLine, type ComparisonRow } from "./schemas";

export const COMPARE_PROMPT_VERSION = 1;

export const COMPARE_SYSTEM = `You match the lines of two home-renovation bids for the same job.
Each line has an id, an item name, and a pricing unit. Pair a line of bid A with the line of bid B that covers the same work
("vanity and top" ~ "vanity", "demo and haul-away" ~ "demo"). A line with no counterpart gets a pair with only one id.
Use every id at most once. Give each pair a short neutral item name. Do not invent ids.`;

export const pairsSchema = Schema.object({
  properties: {
    pairs: Schema.array({
      items: Schema.object({
        properties: { item: Schema.string(), a_id: Schema.string(), b_id: Schema.string() },
        optionalProperties: ["a_id", "b_id"],
      }),
    }),
  },
});

interface Pair {
  item?: string;
  a_id?: string | null;
  b_id?: string | null;
}

export interface CompareResult {
  comparison: Comparison;
  source: "in_cloud" | "on_device" | "cache";
  model: string;
  /** Things the code corrected in the model answer (unknown ids, double use). */
  problems: string[];
}

function describeLines(bid: CloudBid): string {
  return bid.lines.map((l) => `- id ${l.id}: ${l.item}${l.scope ? ` (${l.scope})` : ""}, unit ${l.unit}`).join("\n");
}

const dollars = (l: CloudLine | undefined) => (l?.total_cents === undefined ? null : l.total_cents / 100);

export function buildRows(a: CloudBid, b: CloudBid, pairs: Pair[]): { rows: ComparisonRow[]; problems: string[] } {
  const byA = new Map(a.lines.map((l) => [l.id, l]));
  const byB = new Map(b.lines.map((l) => [l.id, l]));
  const usedA = new Set<string>();
  const usedB = new Set<string>();
  const problems: string[] = [];
  const rows: ComparisonRow[] = [];

  const take = (side: "a" | "b", id: string | null | undefined): CloudLine | undefined => {
    if (!id) return undefined;
    const map = side === "a" ? byA : byB;
    const used = side === "a" ? usedA : usedB;
    const l = map.get(id);
    if (!l) {
      problems.push(`unknown ${side}_id ${id}`);
      return undefined;
    }
    if (used.has(id)) {
      problems.push(`${side}_id ${id} used twice`);
      return undefined;
    }
    used.add(id);
    return l;
  };

  for (const p of pairs) {
    const la = take("a", p.a_id);
    const lb = take("b", p.b_id);
    if (!la && !lb) continue;
    rows.push({
      item: p.item?.trim() || la?.item || lb!.item,
      bid_a: dollars(la),
      bid_b: dollars(lb),
      missing_in: !la ? "A" : !lb ? "B" : null,
    });
  }
  for (const l of a.lines) if (!usedA.has(l.id)) rows.push({ item: l.item, bid_a: dollars(l), bid_b: null, missing_in: "B" });
  for (const l of b.lines) if (!usedB.has(l.id)) rows.push({ item: l.item, bid_a: null, bid_b: dollars(l), missing_in: "A" });
  return { rows, problems };
}

/** A cached table is trusted only if its amounts are exactly the two bids' own line totals. */
export function matchesBids(c: Comparison, a: CloudBid, b: CloudBid): boolean {
  const sorted = (xs: number[]) => [...xs].sort((x, y) => x - y).join(",");
  const linesOf = (bid: CloudBid) => sorted(bid.lines.filter((l) => l.total_cents !== undefined).map((l) => l.total_cents! / 100));
  const rowsOf = (pick: "bid_a" | "bid_b") => sorted(c.rows.map((r) => r[pick]).filter((v): v is number => v !== null));
  const total = (bid: CloudBid) => bid.lines.reduce((s, l) => s + (l.total_cents ?? 0), 0) / 100;
  return c.label_a === a.label && c.label_b === b.label && rowsOf("bid_a") === linesOf(a) && rowsOf("bid_b") === linesOf(b) && c.total_a === total(a) && c.total_b === total(b);
}

export async function compareBids(
  bidA: CloudBid,
  bidB: CloudBid,
  deps: { model: JsonModel; cache?: ComparisonCache; uid?: string },
): Promise<CompareResult> {
  const a = CloudBid.parse(bidA);
  const b = CloudBid.parse(bidB);
  const key = deps.cache && deps.uid ? await cacheKey(a, b, deps.model.name, COMPARE_PROMPT_VERSION) : null;
  const cacheProblems: string[] = [];
  if (key && deps.cache && deps.uid) {
    const hit = await deps.cache.get(deps.uid, key);
    if (hit && matchesBids(hit.comparison, a, b)) return { comparison: hit.comparison, source: "cache", model: hit.model, problems: [] };
    if (hit) cacheProblems.push("cached table did not match the bids");
  }

  const prompt = `Bid A (${a.label}):\n${describeLines(a)}\n\nBid B (${b.label}):\n${describeLines(b)}`;
  const res = await deps.model.generateJson(prompt, pairsSchema, COMPARE_SYSTEM);
  const pairs = ((res.json as { pairs?: Pair[] } | null)?.pairs ?? []).filter((p) => p && typeof p === "object");
  const built = buildRows(a, b, pairs);
  const rows = built.rows;
  const problems = [...cacheProblems, ...built.problems];
  const comparison = Comparison.parse({
    label_a: a.label,
    label_b: b.label,
    rows,
    total_a: a.lines.reduce((s, l) => s + (l.total_cents ?? 0), 0) / 100,
    total_b: b.lines.reduce((s, l) => s + (l.total_cents ?? 0), 0) / 100,
  });

  if (key && deps.cache && deps.uid) {
    const value = {
      comparison,
      model: deps.model.name,
      prompt_version: COMPARE_PROMPT_VERSION,
      created_at: Date.now(),
      n_rows: rows.length,
      n_missing: rows.filter((r) => r.missing_in !== null).length,
    };
    assertNoSpeech(value);
    try {
      await deps.cache.set(deps.uid, key, value);
    } catch (e) {
      // The comparison itself is fine; a cache that refuses the write (rules, network) must not lose it.
      problems.push(`cache write failed: ${e instanceof Error ? e.message : String(e)}`);
    }
  }
  return { comparison, source: res.source, model: deps.model.name, problems };
}
