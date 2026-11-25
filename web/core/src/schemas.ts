// Shared shapes. Field names match the Swift Codable keys (ios/HeardYouSayCore/Sources/HYSCore/Estimate.swift).
import { z } from "zod";

export const RateUnit = z.enum(["lump", "sq ft", "ft", "each", "hour"]);
export type RateUnit = z.infer<typeof RateUnit>;

/** One line heard on the phone. Lives on the device; `sentence_id` never leaves it. */
export const LineItem = z.object({
  id: z.string(),
  item: z.string().min(1),
  scope: z.string().nullable(),
  qty: z.number().nullable(),
  unit: RateUnit,
  price: z.number(),
  includes_material: z.boolean().nullable(),
  confidence: z.number().min(0).max(1),
  sentence_id: z.string(),
  checked: z.boolean(),
});
export type LineItem = z.infer<typeof LineItem>;

/** The only shape of a line that goes to the cloud: checked, no sentence text or id. `strict` rejects anything extra. */
export const CloudLine = z.strictObject({
  id: z.string(),
  item: z.string().min(1),
  scope: z.string().nullable().optional(),
  qty: z.number().nullable().optional(),
  unit: RateUnit,
  price: z.number(),
  includes_material: z.boolean().nullable().optional(),
  total_cents: z.number().int().optional(),
});
export type CloudLine = z.infer<typeof CloudLine>;

/** An item the contractor named without an amount (asked, unclear, a range: `not_priced`) or left out of his price
 *  (`excluded`). Only its name leaves the phone; it is paired by name like a line and never shown as "not mentioned". */
export const OpenItem = z.strictObject({
  id: z.string(),
  item: z.string().min(1),
  status: z.enum(["not_priced", "excluded"]),
});
export type OpenItem = z.infer<typeof OpenItem>;

export const CloudBid = z.strictObject({
  label: z.string(),
  lines: z.array(CloudLine),
  total_cents: z.number().int(),
  open: z.array(OpenItem).optional(),
});
export type CloudBid = z.infer<typeof CloudBid>;

export const ChecklistItem = z.object({
  item: z.string(),
  aliases: z.array(z.string()).default([]),
  required: z.boolean(),
  covered: z.boolean().default(false),
  owner: z.boolean().default(false),
  material_matters: z.boolean().default(false),
});
export const Checklist = z.object({ items: z.array(ChecklistItem) });
export type Checklist = z.infer<typeof Checklist>;

/** One row of the side-by-side table. Amounts are line totals in dollars, filled in by code. */
export const ComparisonRow = z.strictObject({
  item: z.string(),
  bid_a: z.number().nullable(),
  bid_b: z.number().nullable(),
  /** The contractor who did not name this work at all. Named without an amount is not "missing" (amount null). */
  missing_in: z.enum(["A", "B"]).nullable(),
  /** The contractor said it is not in his price. */
  excluded_a: z.boolean().optional(),
  excluded_b: z.boolean().optional(),
});
export type ComparisonRow = z.infer<typeof ComparisonRow>;

export const Comparison = z.strictObject({
  label_a: z.string(),
  label_b: z.string(),
  rows: z.array(ComparisonRow),
  /** Sum of priced lines; rate lines whose quantity was not said are not in it (see unpriced_*). */
  total_a: z.number(),
  total_b: z.number(),
  unpriced_a: z.number().int().optional(),
  unpriced_b: z.number().int().optional(),
});
export type Comparison = z.infer<typeof Comparison>;

export const Email = z.strictObject({ subject: z.string(), body: z.string() });
export type Email = z.infer<typeof Email>;

/** Per-walkthrough metadata stored in Firestore: counts and timings only, never text. */
export const RunMeta = z.strictObject({
  created_at: z.number(),
  sentences_on_device: z.number().int().nonnegative(),
  sentences_to_cloud: z.number().int().nonnegative(),
  lines_heard: z.number().int().nonnegative(),
  lines_confirmed: z.number().int().nonnegative(),
  cloud_calls: z.number().int().nonnegative(),
  device_ms_p50: z.number().nonnegative().optional(),
  model: z.string(),
  parse_mode: z.enum(["tools_span", "generable_span"]),
});
export type RunMeta = z.infer<typeof RunMeta>;

/** One match the cloud model proposed: which line of bid A goes with which line of bid B. */
export const Pair = z.strictObject({
  item: z.string().optional(),
  a_id: z.string().nullable().optional(),
  b_id: z.string().nullable().optional(),
});
export type Pair = z.infer<typeof Pair>;
