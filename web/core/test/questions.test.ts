import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { biggestDifference, comparisonQuestions } from "../src/questions";
import type { Comparison } from "../src/schemas";

// The same cases run in Swift (ios/HeardYouSayCore/Tests/HYSCoreTests/CompareQuestionsTests.swift).
const fixture = JSON.parse(readFileSync(new URL("../../../shared/fixtures/compare-questions.json", import.meta.url), "utf8")) as {
  cases: { name: string; comparison: Comparison; biggest: { row: number; higher: "A" | "B"; cents: number } | null; questions: { A: string[]; B: string[] } }[];
};

describe("questions for tomorrow — shared fixture (same cases as Swift)", () => {
  for (const c of fixture.cases) {
    it(c.name, () => {
      expect(biggestDifference(c.comparison)).toEqual(c.biggest);
      expect(comparisonQuestions("A", c.comparison)).toEqual(c.questions.A);
      expect(comparisonQuestions("B", c.comparison)).toEqual(c.questions.B);
    });
  }
});
