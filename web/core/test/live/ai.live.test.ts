// Live Firebase AI Logic check: two calls on gemini-3.5-flash-lite (ONLY_IN_CLOUD) — bid comparison and
// confirmation email. Run: HYS_LIVE_AI=1 HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live:ai
// Spends 2 of the project's 500 daily flash-lite calls; quota resets at midnight Pacific (08:00Z).
import { deleteApp } from "firebase/app";
import { afterAll, describe, expect, it } from "vitest";
import { compareBids, type CompareResult } from "../../src/compare";
import { draftConfirmationEmail } from "../../src/email";
import { cloudJsonModel } from "../../src/firebase";
import { bidA, bidB } from "../helpers";
import { appWithAppCheck } from "./setup";

const { app, ai } = appWithAppCheck("live-ai");
const model = cloudJsonModel(ai, process.env.HYS_LIVE_MODEL ?? "gemini-3.5-flash-lite");
let first: CompareResult;

afterAll(async () => {
  await deleteApp(app);
});

describe.skipIf(!process.env.HYS_LIVE_AI)("live: Firebase AI Logic (2 calls)", () => {
  it("compares two bids in the cloud; every amount in the table comes from the bids", async () => {
    const t0 = performance.now();
    first = await compareBids(bidA, bidB, { model });
    console.log(JSON.stringify({ step: "compare", ms: Math.round(performance.now() - t0), source: first.source, problems: first.problems, rows: first.comparison.rows }));
    expect(first.source).toBe("in_cloud");
    expect(first.problems).toEqual([]);
    const amountsA = new Set(bidA.lines.map((l: { total_cents?: number }) => (l.total_cents ?? 0) / 100));
    const amountsB = new Set(bidB.lines.map((l: { total_cents?: number }) => (l.total_cents ?? 0) / 100));
    for (const r of first.comparison.rows) {
      if (r.bid_a !== null) expect(amountsA.has(r.bid_a)).toBe(true);
      if (r.bid_b !== null) expect(amountsB.has(r.bid_b)).toBe(true);
    }
    const used = first.comparison.rows.reduce((n, r) => n + (r.bid_a !== null ? 1 : 0) + (r.bid_b !== null ? 1 : 0), 0);
    expect(used).toBe(bidA.lines.length + bidB.lines.length);
  }, 60000);

  it("writes a confirmation email; code checks every dollar amount", async () => {
    const t0 = performance.now();
    const r = await draftConfirmationEmail("A", bidA, first.comparison, { model });
    console.log(JSON.stringify({ step: "email", ms: Math.round(performance.now() - t0), verified: r.verified, fallback: r.fallback, problems: r.problems, subject: r.email.subject, body: r.email.body }));
    expect(r.email.body.length).toBeGreaterThan(20);
    expect(r.verified || r.fallback).toBe(true);
  }, 60000);
});
