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

const goodBody = "Hi,\n\nThis is what I heard: vanity and top {{L1}}, floor tile {{L2}}, demo and haul-away {{L3}}, permit {{L4}}, toilet {{L5}}. Total {{TOTAL}}.\n\nCould you confirm whether a glass shower door is included?\n\nThanks";

describe("confirmation email — the model writes prose with placeholders, code writes every amount", () => {
  it("formats cents like the phone does", () => {
    expect([formatCents(420000), formatCents(850), formatCents(106250), formatCents(0)]).toEqual(["$4,200", "$8.50", "$1,062.50", "$0"]);
  });

  it("finds dollar amounts in text", () => {
    expect(moneyAmountsIn("Vanity $4,200, tile $1,062.50 and $8.50/ft; total $8,062.50")).toEqual([420000, 106250, 850, 806250]);
  });

  it("fills placeholders with the bid's own amounts, each next to its own item", async () => {
    const r = await draftConfirmationEmail("A", bidA, await comparison(), { model: new ScriptedModel("m", [{ subject: "Confirming your bathroom quote", body: goodBody }]) });
    expect(r.verified).toBe(true);
    expect(r.fallback).toBe(false);
    expect(r.email.body).toContain("vanity and top $4,200");
    expect(r.email.body).toContain("floor tile $12.50 a sq ft × 85 = $1,062.50");
    expect(r.email.body).toContain("Total $8,062.50");
    expect(r.email.body).not.toContain("{{");
  });

  it("the prompt carries placeholders and item names, never the amounts", async () => {
    const model = new ScriptedModel("m", [{ subject: "s", body: "Total {{TOTAL}}" }]);
    await draftConfirmationEmail("A", bidA, await comparison(), { model });
    const p = model.prompts[0]!.prompt;
    expect(p).toContain("{{L1}}");
    expect(p).toContain("vanity and top");
    expect(p).toContain("glass shower door");
    expect(p).not.toMatch(/\$|4,200|4200|sentence/);
  });

  it.each([
    ["a digit", "Vanity {{L1}}, tile $1,600. Total {{TOTAL}}.", "model wrote a number"],
    ["a number in words", "Vanity {{L1}}, tile sixteen hundred. Total {{TOTAL}}.", "model wrote a number in words"],
    ["an unknown placeholder", "Vanity {{L9}}. Total {{TOTAL}}.", "unknown placeholder {{L9}}"],
    ["no total", "Vanity {{L1}}.", "total placeholder missing"],
  ])("rejects %s and falls back to the plain template", async (_name, body, problem) => {
    const r = await draftConfirmationEmail("A", bidA, await comparison(), { model: new ScriptedModel("m", [{ subject: "Quote", body }]) });
    expect(r.verified).toBe(false);
    expect(r.fallback).toBe(true);
    expect(r.problems).toContain(problem);
    expect(r.email.body).toContain("vanity and top: $4,200");
    expect(r.email.body).toContain("Total: $8,062.50");
    expect(r.email.body).toContain("glass shower door");
  });

  it("small counts in prose are fine (\"one quick question\")", async () => {
    const r = await draftConfirmationEmail("A", bidA, await comparison(), { model: new ScriptedModel("m", [{ subject: "Quote", body: "One quick question about two items. Total {{TOTAL}}." }]) });
    expect(r.verified).toBe(true);
  });

  it("a subject with a number is rejected too", async () => {
    const r = await draftConfirmationEmail("A", bidA, await comparison(), { model: new ScriptedModel("m", [{ subject: "Your $8,062 quote", body: "Total {{TOTAL}}." }]) });
    expect(r.fallback).toBe(true);
  });

  it("falls back when the model fails, and says so", async () => {
    const r = await draftConfirmationEmail("B", bidB, await comparison(), { model: new ScriptedModel("m", [new Error("500 high demand")]) });
    expect(r.fallback).toBe(true);
    expect(r.problems[0]).toMatch(/500 high demand/);
    expect(r.email.body).toContain("permit");
  });
});
