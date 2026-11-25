// Evening comparison of two bids, ONLY_IN_CLOUD. The model sees item names and units, never prices or
// speech; it only says which line of bid A matches which line of bid B. Every amount is filled in by code.
import { Schema } from "firebase/ai";
import { cacheKey, type ComparisonCache } from "./cache";
import type { JsonModel } from "./model";
import { assertNoSpeech } from "./payload";
import { CloudBid, Comparison, type CloudLine, type ComparisonRow, type OpenItem, type Pair } from "./schemas";

export const COMPARE_PROMPT_VERSION = 2;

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

export interface CompareResult {
  comparison: Comparison;
  source: "in_cloud" | "on_device" | "cache";
  model: string;
  /** Things the code corrected in the model answer (unknown ids, double use). */
  problems: string[];
}

function describeLines(bid: CloudBid): string {
  return [
    ...bid.lines.map((l) => `- id ${l.id}: ${l.item}${l.scope ? ` (${l.scope})` : ""}, unit ${l.unit}`),
    ...(bid.open ?? []).map((o) => `- id ${o.id}: ${o.item}, no amount`),
  ].join("\n");
}

const dollars = (l: CloudLine | undefined) => (l?.total_cents === undefined ? null : l.total_cents / 100);

type Entry = { kind: "line"; line: CloudLine } | { kind: "open"; open: OpenItem };
const entryItem = (e: Entry) => (e.kind === "line" ? e.line.item : e.open.item);
const entryDollars = (e: Entry | undefined) => (e?.kind === "line" ? dollars(e.line) : null);
const entryExcluded = (e: Entry | undefined) => e?.kind === "open" && e.open.status === "excluded";

export function buildRows(a: CloudBid, b: CloudBid, pairs: Pair[]): { rows: ComparisonRow[]; problems: string[] } {
  const entries = (bid: CloudBid): Entry[] => [
    ...bid.lines.map((line): Entry => ({ kind: "line", line })),
    ...(bid.open ?? []).map((open): Entry => ({ kind: "open", open })),
  ];
  const id = (e: Entry) => (e.kind === "line" ? e.line.id : e.open.id);
  const byA = new Map(entries(a).map((e) => [id(e), e]));
  const byB = new Map(entries(b).map((e) => [id(e), e]));
  const usedA = new Set<string>();
  const usedB = new Set<string>();
  const problems: string[] = [];
  const rows: ComparisonRow[] = [];
  const row = (item: string, ea: Entry | undefined, eb: Entry | undefined): ComparisonRow => ({
    item,
    bid_a: entryDollars(ea),
    bid_b: entryDollars(eb),
    missing_in: !ea ? "A" : !eb ? "B" : null,
    ...(entryExcluded(ea) ? { excluded_a: true } : {}),
    ...(entryExcluded(eb) ? { excluded_b: true } : {}),
  });

  const take = (side: "a" | "b", id: string | null | undefined): Entry | undefined => {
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
    rows.push(row(p.item?.trim() || (la ? entryItem(la) : entryItem(lb!)), la, lb));
  }
  for (const e of entries(a)) if (!usedA.has(id(e))) rows.push(row(entryItem(e), e, undefined));
  for (const e of entries(b)) if (!usedB.has(id(e))) rows.push(row(entryItem(e), undefined, e));
  return { rows, problems };
}

function makeComparison(a: CloudBid, b: CloudBid, rows: ComparisonRow[]): Comparison {
  const total = (bid: CloudBid) => bid.lines.reduce((s, l) => s + (l.total_cents ?? 0), 0) / 100;
  const unpriced = (bid: CloudBid) => bid.lines.filter((l) => l.total_cents === undefined).length;
  return Comparison.parse({ label_a: a.label, label_b: b.label, rows, total_a: total(a), total_b: total(b), unpriced_a: unpriced(a), unpriced_b: unpriced(b) });
}

export async function compareBids(
  bidA: CloudBid,
  bidB: CloudBid,
  deps: { model: JsonModel; cache?: ComparisonCache; uid?: string },
): Promise<CompareResult> {
  const a = CloudBid.parse(bidA);
  const b = CloudBid.parse(bidB);
  const key = deps.cache && deps.uid ? await cacheKey(a, b, deps.model.name, COMPARE_PROMPT_VERSION) : null;
  const problems: string[] = [];
  if (key && deps.cache && deps.uid) {
    const hit = await deps.cache.get(deps.uid, key);
    if (hit) {
      const rebuilt = buildRows(a, b, hit.pairs);
      if (rebuilt.problems.length === 0 && hit.pairs.length > 0) {
        return { comparison: makeComparison(a, b, rebuilt.rows), source: "cache", model: hit.model, problems: [] };
      }
      problems.push("cached pairing did not match the bids");
    }
  }

  const prompt = `Bid A (${a.label}):\n${describeLines(a)}\n\nBid B (${b.label}):\n${describeLines(b)}`;
  const res = await deps.model.generateJson(prompt, pairsSchema, COMPARE_SYSTEM);
  const raw = (res.json as { pairs?: unknown[] } | null)?.pairs ?? [];
  const pairs: Pair[] = [];
  for (const p of raw) {
    if (!p || typeof p !== "object") continue;
    const q = p as Record<string, unknown>;
    pairs.push({
      item: typeof q.item === "string" ? q.item : undefined,
      a_id: typeof q.a_id === "string" ? q.a_id : null,
      b_id: typeof q.b_id === "string" ? q.b_id : null,
    });
  }
  const built = buildRows(a, b, pairs);
  problems.push(...built.problems);
  if (pairs.length === 0) problems.push("model matched no lines");
  const comparison = makeComparison(a, b, built.rows);

  // Cache only a clean answer: something matched and the code corrected nothing.
  if (key && deps.cache && deps.uid && pairs.length > 0 && built.problems.length === 0) {
    const value = {
      pairs,
      model: deps.model.name,
      prompt_version: COMPARE_PROMPT_VERSION,
      created_at: Date.now(),
      n_rows: built.rows.length,
      n_missing: built.rows.filter((r) => r.missing_in !== null).length,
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
