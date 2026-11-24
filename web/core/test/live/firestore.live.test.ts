// Live Firestore check without model calls: anonymous Auth, users/{uid} cache under the deployed rules
// (with the per-user document budget: needs the firestore.rules of this branch deployed),
// App Check enforced for Firestore (a client without App Check is refused).
// Run: HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live
import { deleteApp } from "firebase/app";
import { doc, getFirestore, setDoc } from "firebase/firestore";
import { afterAll, describe, expect, it } from "vitest";
import { compareBids, type CompareResult } from "../../src/compare";
import { signInAnonymous } from "../../src/firebase";
import { comparisonCacheFor, toStored, writeAnonymousRunMeta, writeRunMeta } from "../../src/firestore";
import { bidA, bidB, ScriptedModel } from "../helpers";
import { appWithAppCheck, appWithoutAppCheck } from "./setup";

const withCheck = appWithAppCheck("live-fs");
const without = appWithoutAppCheck("live-fs-control");
const db = getFirestore(withCheck.app);
const pairs = { pairs: [{ item: "vanity", a_id: "a1", b_id: "b1" }, { item: "tile", a_id: "a2", b_id: "b2" }, { item: "demo", a_id: "a3", b_id: "b3" }, { item: "permit", a_id: "a4" }, { item: "toilet", a_id: "a5", b_id: "b4" }, { item: "glass shower door", b_id: "b5" }] };
const a = { ...bidA, label: `Bid A ${new Date().toISOString()}` }; // fresh key every run
let uid = "";
let first: CompareResult;

afterAll(async () => {
  await deleteApp(withCheck.app);
  await deleteApp(without.app);
});

describe("live: anonymous Auth + Firestore with App Check enforced", () => {
  it("signs in anonymously", async () => {
    uid = await signInAnonymous(withCheck.app);
    expect(uid.length).toBeGreaterThan(10);
  }, 30000);

  it("stores a comparison under users/{uid} and reads it back from Firestore", async () => {
    const model = new ScriptedModel("gemini-3.5-flash-lite", [pairs]);
    first = await compareBids(a, bidB, { model, cache: comparisonCacheFor(db, uid), uid });
    expect(first.problems).toEqual([]);
    const again = await compareBids(a, bidB, { model, cache: comparisonCacheFor(db, uid), uid });
    console.log(JSON.stringify({ step: "firestore-cache", first: first.source, again: again.source, model_calls: model.prompts.length }));
    expect(again.source).toBe("cache");
    expect(again.comparison).toEqual(first.comparison);
    expect(model.prompts).toHaveLength(1);
  }, 60000);

  it("the content-addressed cache works too (get + create)", async () => {
    const model = new ScriptedModel("gemini-3.5-flash-lite", [pairs]);
    const b = { ...bidB, label: `Bid B ${new Date().toISOString()}` };
    const r1 = await compareBids(a, b, { model, cache: comparisonCacheFor(db, null), uid: "-" });
    const r2 = await compareBids(a, b, { model, cache: comparisonCacheFor(db, null), uid: "-" });
    console.log(JSON.stringify({ step: "content-cache", first: r1.source, again: r2.source, problems: r1.problems }));
    expect(r1.problems).toEqual([]);
    expect(r2.source).toBe("cache");
  }, 60000);

  it("the deployed rules refuse a document carrying speech, even for the owner with App Check", async () => {
    const stored = toStored({ pairs: [{ item: "permit", a_id: "a4" }], model: "m", prompt_version: 1, created_at: Date.now(), n_rows: 1, n_missing: 0 });
    await expect(setDoc(doc(db, "users", uid, "comparisons", "e".repeat(64)), { ...stored, text: "vanity and top, forty-two hundred" })).rejects.toThrow(/permission/i);
  }, 30000);

  it("another user cannot write into this user's folder", async () => {
    const stored = toStored({ pairs: [{ item: "permit", a_id: "a4" }], model: "m", prompt_version: 1, created_at: Date.now(), n_rows: 1, n_missing: 0 });
    await expect(setDoc(doc(db, "users", "someone-else", "comparisons", "d".repeat(64)), stored)).rejects.toThrow(/permission/i);
  }, 30000);

  it("writes walkthrough counters (metadata only) under users/{uid}/runs and runs/{uuid}", async () => {
    const meta = { created_at: Date.now(), sentences_on_device: 214, sentences_to_cloud: 3, lines_heard: 9, lines_confirmed: 7, cloud_calls: 2, device_ms_p50: 1600, model: "gemini-3.5-flash-lite", parse_mode: "generable_span" as const };
    await writeRunMeta(db, uid, crypto.randomUUID(), meta);
    await writeAnonymousRunMeta(db, crypto.randomUUID(), meta);
    await expect(writeRunMeta(db, uid, crypto.randomUUID(), { ...meta, note: "x" } as never)).rejects.toThrow();
    console.log(JSON.stringify({ step: "run-meta", written: 2 }));
  }, 30000);

  it("the deployed rules refuse a users/{uid} document that did not pay a budget step", async () => {
    const meta = { created_at: Date.now(), sentences_on_device: 1, sentences_to_cloud: 0, lines_heard: 1, lines_confirmed: 1, cloud_calls: 0, model: "m", parse_mode: "tools_span", seq: 1 };
    await expect(setDoc(doc(db, "users", uid, "runs", crypto.randomUUID()), meta)).rejects.toThrow(/permission/i);
    console.log(JSON.stringify({ step: "budget-unpaid-refused", refused: true }));
  }, 30000);

  it("control: a signed-in client WITHOUT App Check is refused", async () => {
    const uid2 = await signInAnonymous(without.app);
    const stored = toStored({ pairs: [{ item: "permit", a_id: "a4" }], model: "m", prompt_version: 1, created_at: Date.now(), n_rows: 1, n_missing: 0 });
    await expect(setDoc(doc(getFirestore(without.app), "users", uid2, "comparisons", "f".repeat(64)), stored)).rejects.toThrow(/permission/i);
    console.log(JSON.stringify({ step: "no-appcheck-control", refused: true }));
  }, 30000);
});
