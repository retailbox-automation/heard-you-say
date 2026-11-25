import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { compareBids, COMPARE_PROMPT_VERSION, COMPARE_SYSTEM, pairsSchema } from "../src/compare";
import type { CloudBid } from "../src/schemas";
import { ScriptedModel } from "./helpers";

// The same cases run in Swift (ios/HeardYouSayCore/Tests/HYSCoreTests/BidComparisonTests.swift).
const fixture = JSON.parse(readFileSync(new URL("../../../shared/fixtures/compare.json", import.meta.url), "utf8")) as {
  system: string;
  prompt_version: number;
  schema: unknown;
  bid_a: CloudBid;
  bid_b: CloudBid;
  cases: { name: string; bid_a?: CloudBid; bid_b?: CloudBid; model_answer: unknown; prompt: string; comparison: unknown; problems: string[] }[];
};

describe("compareBids — shared fixture (same cases as Swift)", () => {
  it("uses the system prompt and prompt version of the fixture", () => {
    expect(COMPARE_SYSTEM).toBe(fixture.system);
    expect(COMPARE_PROMPT_VERSION).toBe(fixture.prompt_version);
  });

  it("asks the model for the response schema of the fixture", () => {
    expect(JSON.parse(JSON.stringify(pairsSchema))).toEqual(fixture.schema);
  });

  for (const c of fixture.cases) {
    it(c.name, async () => {
      const model = new ScriptedModel("m", [c.model_answer]);
      const r = await compareBids(c.bid_a ?? fixture.bid_a, c.bid_b ?? fixture.bid_b, { model });
      expect(model.prompts[0]!.prompt).toBe(c.prompt);
      expect(r.comparison).toEqual(c.comparison);
      expect(r.problems).toEqual(c.problems);
    });
  }
});
