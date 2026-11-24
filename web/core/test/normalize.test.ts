import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { amountFromWords, spokenAmounts, type RateUnit } from "../src/normalize";

type SpanCase = { words: string; unit: RateUnit; value: number | null };
type SentenceCase = { id: string; src: string; text: string; amounts: [number, RateUnit | null, "ft" | "sq ft" | null][] };

const fixtures = JSON.parse(
  readFileSync(new URL("../../../shared/fixtures/spoken-numbers.json", import.meta.url), "utf8"),
) as { span: SpanCase[]; sentence: SentenceCase[] };

describe("amountFromWords (model gives the verbatim price words, code computes the number)", () => {
  it.each(fixtures.span.map((c) => [`${JSON.stringify(c.words)} (${c.unit})`, c] as const))("%s", (_name, c) => {
    expect(amountFromWords(c.words, c.unit)).toBe(c.value);
  });
});

describe("spokenAmounts (every amount in a sentence, with rate unit and measure)", () => {
  it.each(fixtures.sentence.map((c) => [`${c.id} ${c.text}`, c] as const))("%s", (_name, c) => {
    const got = spokenAmounts(c.text).map((a) => [a.value, a.unit, a.measure]);
    expect(got).toEqual(c.amounts);
  });

  it("reports character offsets that point back into the sentence", () => {
    const text = "Vanity and top, installed, forty-two hundred.";
    const [a] = spokenAmounts(text);
    expect(a).toBeDefined();
    expect(text.slice(a!.start, a!.end)).toBe("forty-two hundred");
  });

  it("marks both ends of a spoken range", () => {
    const got = spokenAmounts("Plus or minus, like, five to six thousand for the deck.");
    expect(got.map((a) => a.range)).toEqual([true, true]);
  });

  it("does not read a lone article or 'oh' as a number", () => {
    expect(spokenAmounts("Oh, a vanity like that, we'd talk.")).toEqual([]);
  });
});

describe("coverage on the HYS1 walkthrough sets (regression guard)", () => {
  const F = new URL("../../../shared/fixtures/hys1/", import.meta.url);
  const rows = (name: string) =>
    readFileSync(new URL(name, F), "utf8")
      .split("\n")
      .filter(Boolean)
      .map((l) => JSON.parse(l) as { id: string; text: string; gold?: { type: string; price?: number }[] });

  function found(goldFile: string, textFile: string) {
    const gold = new Map(rows(goldFile).map((r) => [r.id, r.gold ?? []]));
    let n = 0;
    let ok = 0;
    for (const r of rows(textFile)) {
      const values = spokenAmounts(r.text).map((a) => a.value);
      for (const g of gold.get(r.id) ?? []) {
        if (g.type !== "line" || !g.price) continue;
        n++;
        if (values.includes(g.price)) ok++;
      }
    }
    return { n, ok };
  }

  it("finds every priced line of the independent holdout text (129/129)", () => {
    expect(found("holdout.jsonl", "holdout.jsonl")).toEqual({ n: 129, ok: 129 });
  });

  it("finds at least 286/288 priced lines of the template set", () => {
    const r = found("phrases.jsonl", "phrases.jsonl");
    expect(r.n).toBe(288);
    expect(r.ok).toBeGreaterThanOrEqual(286);
  });

  it("finds the price in at least 106/129 on-device transcripts of the holdout (speech errors cap this)", () => {
    const r = found("holdout.jsonl", "asr_clean_holdout.jsonl");
    expect(r.ok).toBeGreaterThanOrEqual(106);
  });
});
