import { describe, expect, it } from "vitest";
import { compareBids } from "../src/compare";
import { draftConfirmationEmail, moneyAmountsIn } from "../src/email";
import { formatCents } from "../src/money";
import { bidA, bidB, ScriptedModel } from "./helpers";

const pairs = {
  pairs: [
    { item: "vanity", a_id: "a1", b_id: "b1" },
    { item: "tile", a_id: "a2", b_id: "b2" },
    { item: "demo", a_id: "a3", b_id: "b3" },
    { item: "permit", a_id: "a4" },
    { item: "toilet", a_id: "a5", b_id: "b4" },
    { item: "glass shower door", b_id: "b5" },
  ],
};

async function comparison() {
  return (await compareBids(bidA, bidB, { model: new ScriptedModel("m", [pairs]) })).comparison;
}

describe("confirmation email — written by the cloud model, every dollar amount checked by code", () => {
  it("formats cents like the phone does", () => {
    expect([formatCents(420000), formatCents(850), formatCents(106250), formatCents(0)]).toEqual(["$4,200", "$8.50", "$1,062.50", "$0"]);
  });

  it("finds dollar amounts in text", () => {
    expect(moneyAmountsIn("Vanity $4,200, tile $1,062.50 and $8.50/ft; total $8,062.50")).toEqual([420000, 106250, 850, 806250]);
  });

  it("accepts a model email whose amounts all come from the bid", async () => {
    const model = new ScriptedModel("m", [
      { subject: "Confirming your bathroom quote", body: "Hi,\n\nThis is what I heard: vanity and top $4,200, floor tile $12.50 a sq ft for 85 sq ft ($1,062.50), demo and haul-away $1,800, permit $350, toilet $650. Total $8,062.50.\n\nCould you confirm whether a glass shower door is included?\n\nThanks" },
    ]);
    const r = await draftConfirmationEmail("A", bidA, await comparison(), { model });
    expect(r.verified).toBe(true);
    expect(r.fallback).toBe(false);
    expect(r.email.subject).toBe("Confirming your bathroom quote");
  });

  it("asks the model about lines missing from this bid that the other bid has", async () => {
    const model = new ScriptedModel("m", [{ subject: "s", body: "Total $8,062.50" }]);
    await draftConfirmationEmail("A", bidA, await comparison(), { model });
    const p = model.prompts[0]!.prompt;
    expect(p).toContain("glass shower door");
    expect(p).toContain("$8,062.50");
    expect(p).not.toContain("sentence");
  });

  it("rejects an email with an amount that is not in the bid and falls back to the plain template", async () => {
    const model = new ScriptedModel("m", [{ subject: "Quote", body: "Vanity $4,200 and tile $1,600. Total $8,062.50." }]);
    const r = await draftConfirmationEmail("A", bidA, await comparison(), { model });
    expect(r.verified).toBe(false);
    expect(r.fallback).toBe(true);
    expect(r.problems).toContain("amount $1,600 is not in the bid");
    expect(r.email.body).toContain("vanity and top: $4,200");
    expect(r.email.body).toContain("Total: $8,062.50");
    expect(r.email.body).toContain("glass shower door");
    expect(moneyAmountsIn(r.email.body).every((c) => [420000, 106250, 1250, 180000, 35000, 65000, 806250].includes(c))).toBe(true);
  });

  it("falls back when the email drops the total", async () => {
    const model = new ScriptedModel("m", [{ subject: "Quote", body: "Vanity $4,200." }]);
    const r = await draftConfirmationEmail("A", bidA, await comparison(), { model });
    expect(r.fallback).toBe(true);
    expect(r.problems).toContain("total $8,062.50 missing");
  });

  it("falls back when the model fails, and says so", async () => {
    const model = new ScriptedModel("m", [new Error("500 high demand")]);
    const r = await draftConfirmationEmail("B", bidB, await comparison(), { model });
    expect(r.fallback).toBe(true);
    expect(r.problems[0]).toMatch(/500 high demand/);
    expect(r.email.body).toContain("permit");
  });
});
