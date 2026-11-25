// Questions for tomorrow, written by code from the rows of an evening comparison (never by a model).
// Mirrors ios/HeardYouSayCore/Sources/HYSCore/CompareQuestions.swift; both run shared/fixtures/compare-questions.json.
import { formatCents } from "./money";
import type { Comparison } from "./schemas";

export type Side = "A" | "B";

export interface BiggestDifference {
  /** Index of the row in `comparison.rows`. */
  row: number;
  higher: Side;
  cents: number;
}

const cents = (dollars: number) => Math.round(dollars * 100);
const label = (item: string) => {
  const t = item.trim();
  return t.charAt(0).toUpperCase() + t.slice(1);
};

/** The single biggest difference between two amounts of one row (first row on a tie); null when all are equal. */
export function biggestDifference(c: Comparison): BiggestDifference | null {
  let best: BiggestDifference | null = null;
  c.rows.forEach((r, i) => {
    if (r.bid_a === null || r.bid_b === null) return;
    const d = cents(r.bid_b) - cents(r.bid_a);
    if (d === 0 || (best !== null && Math.abs(d) <= best.cents)) return;
    best = { row: i, higher: d > 0 ? "B" : "A", cents: Math.abs(d) };
  });
  return best;
}

/** "<Item> — is it included?" (only the other side has it), "<Item> — how much?" (named without an amount),
 *  "<Item> — why $X more?" (the biggest difference, asked of the higher side). */
export function comparisonQuestions(side: Side, c: Comparison): string[] {
  const amount = (r: Comparison["rows"][number]) => (side === "A" ? r.bid_a : r.bid_b);
  const excluded = (r: Comparison["rows"][number]) => (side === "A" ? r.excluded_a : r.excluded_b) === true;
  const included = c.rows.filter((r) => r.missing_in === side).map((r) => `${label(r.item)} — is it included?`);
  // Said to be not in the price: nothing to ask about it.
  const howMuch = c.rows
    .filter((r) => r.missing_in !== side && amount(r) === null && !excluded(r))
    .map((r) => `${label(r.item)} — how much?`);
  const big = biggestDifference(c);
  const why = big && big.higher === side ? [`${label(c.rows[big.row]!.item)} — why ${formatCents(big.cents)} more?`] : [];
  return [...included, ...howMuch, ...why];
}
