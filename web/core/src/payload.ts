import { lineTotalCents } from "./money";
import { CloudBid, type LineItem } from "./schemas";

/** Keys that would mean speech is leaving the device. */
const BANNED = new Set(["text", "sentence", "sentence_id", "sentence_text", "transcript", "audio", "words"]);

/** Throws if any key at any depth would carry speech text or audio. */
export function assertNoSpeech(value: unknown, path = "$"): void {
  if (Array.isArray(value)) {
    value.forEach((v, i) => assertNoSpeech(v, `${path}[${i}]`));
    return;
  }
  if (value && typeof value === "object" && !(ArrayBuffer.isView(value) || value instanceof ArrayBuffer)) {
    for (const [k, v] of Object.entries(value)) {
      if (BANNED.has(k)) throw new Error(`speech must not leave the device: ${path}.${k}`);
      assertNoSpeech(v, `${path}.${k}`);
    }
  }
}

/** Checked lines only, as CloudLine (no sentence id), totals computed by code. */
export function toCloudBid(label: string, lines: LineItem[]): CloudBid {
  const out = lines
    .filter((l) => l.checked)
    .map((l) => {
      const total = lineTotalCents(l);
      return {
        id: l.id,
        item: l.item,
        scope: l.scope,
        qty: l.qty,
        unit: l.unit,
        price: l.price,
        includes_material: l.includes_material,
        ...(total === undefined ? {} : { total_cents: total }),
      };
    });
  const bid = CloudBid.parse({ label, lines: out, total_cents: out.reduce((s, l) => s + (l.total_cents ?? 0), 0) });
  assertNoSpeech(bid);
  return bid;
}
