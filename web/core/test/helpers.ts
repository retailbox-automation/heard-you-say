import type { JsonModel, JsonModelResult } from "../src/model";
import type { CloudBid, LineItem } from "../src/schemas";

/** Scripted stand-in for a cloud model: returns queued JSON answers and records every prompt it got. */
export class ScriptedModel implements JsonModel {
  readonly prompts: { system: string; prompt: string }[] = [];
  constructor(
    readonly name: string,
    private readonly answers: unknown[],
  ) {}

  async generateJson(prompt: string, _schema: unknown, system: string): Promise<JsonModelResult> {
    this.prompts.push({ system, prompt });
    if (this.answers.length === 0) throw new Error("ScriptedModel: no answer queued");
    const next = this.answers.shift();
    if (next instanceof Error) throw next;
    return { json: next, source: "in_cloud", modelVersion: this.name };
  }
}

export function line(id: string, item: string, price: number, extra: Partial<LineItem> = {}): LineItem {
  return {
    id,
    item,
    scope: null,
    qty: null,
    unit: "lump",
    price,
    includes_material: null,
    confidence: 1,
    sentence_id: `S-${id}`,
    checked: true,
    ...extra,
  };
}

/** Two synthetic bathroom bids (no real contractors). */
export const bidA: CloudBid = {
  label: "Bid A",
  lines: [
    { id: "a1", item: "vanity and top", unit: "lump", price: 4200, total_cents: 420000 },
    { id: "a2", item: "floor tile", unit: "sq ft", price: 12.5, qty: 85, total_cents: 106250, includes_material: true },
    { id: "a3", item: "demo and haul-away", unit: "lump", price: 1800, total_cents: 180000 },
    { id: "a4", item: "permit", unit: "lump", price: 350, total_cents: 35000 },
    { id: "a5", item: "toilet", unit: "lump", price: 650, total_cents: 65000 },
  ],
  total_cents: 806250,
};

export const bidB: CloudBid = {
  label: "Bid B",
  lines: [
    { id: "b1", item: "vanity", unit: "lump", price: 3900, total_cents: 390000 },
    { id: "b2", item: "tile", unit: "sq ft", price: 14, qty: 85, total_cents: 119000 },
    { id: "b3", item: "demo", unit: "lump", price: 1500, total_cents: 150000 },
    { id: "b4", item: "toilet install", unit: "lump", price: 600, total_cents: 60000 },
    { id: "b5", item: "glass shower door", unit: "lump", price: 1100, total_cents: 110000 },
  ],
  total_cents: 829000,
};
