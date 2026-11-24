import { describe, expect, it } from "vitest";
import { assertNoSpeech, toCloudBid } from "../src/payload";
import { CloudBid, Comparison, LineItem, RunMeta } from "../src/schemas";
import { bidA, line } from "./helpers";

describe("cloud payload — only checked lines leave the phone, never sentence text or audio", () => {
  it("keeps only lines the contractor confirmed", () => {
    const bid = toCloudBid("Bid A", [line("1", "vanity", 4200), line("2", "tile", 14, { checked: false, unit: "ft" })]);
    expect(bid.lines.map((l) => l.item)).toEqual(["vanity"]);
  });

  it("drops the sentence id and computes totals in cents by code", () => {
    const bid = toCloudBid("Bid A", [line("1", "vanity", 4200), line("2", "baseboard", 2.25, { unit: "ft", qty: 60 }), line("3", "tile", 14, { unit: "ft" })]);
    expect(JSON.stringify(bid)).not.toContain("sentence");
    expect(bid.lines.map((l) => l.total_cents)).toEqual([420000, 13500, undefined]);
    expect(bid.total_cents).toBe(433500);
  });

  it("CloudBid schema rejects any extra field (a sentence cannot ride along)", () => {
    const leaky = { ...bidA, lines: [{ ...bidA.lines[0]!, sentence_id: "S-1" }] };
    expect(CloudBid.safeParse(leaky).success).toBe(false);
    expect(CloudBid.safeParse({ ...bidA, transcript: "..." }).success).toBe(false);
  });

  it("assertNoSpeech finds a banned key at any depth", () => {
    expect(() => assertNoSpeech({ a: [{ b: { text: "vanity forty-two hundred" } }] })).toThrow(/text/);
    expect(() => assertNoSpeech({ audio: new Uint8Array(3) })).toThrow(/audio/);
    expect(() => assertNoSpeech(bidA)).not.toThrow();
  });

  it("LineItem schema matches the Swift JSON keys", () => {
    const fromSwift = {
      id: "L1", item: "vanity", scope: "install", qty: null, unit: "lump", price: 4200,
      includes_material: null, confidence: 0.85, sentence_id: "S-1", checked: true,
    };
    expect(LineItem.parse(fromSwift)).toEqual(fromSwift);
  });

  it("RunMeta is metadata only: counts and timings, no free text", () => {
    const ok = { created_at: 1, sentences_on_device: 214, sentences_to_cloud: 3, lines_heard: 9, lines_confirmed: 7, cloud_calls: 2, model: "gemini-3.5-flash-lite", parse_mode: "generable_span" };
    expect(RunMeta.parse(ok)).toEqual(ok);
    expect(RunMeta.safeParse({ ...ok, note: "vanity forty-two hundred" }).success).toBe(false);
  });

  it("Comparison rows follow the contract {item, bid_a, bid_b, missing_in}", () => {
    const c = { label_a: "Bid A", label_b: "Bid B", rows: [{ item: "permit", bid_a: 350, bid_b: null, missing_in: "B" }], total_a: 350, total_b: 0 };
    expect(Comparison.parse(c)).toEqual(c);
    expect(Comparison.safeParse({ ...c, rows: [{ item: "x", bid_a: 1, bid_b: 1, missing_in: "C" }] }).success).toBe(false);
  });
});
