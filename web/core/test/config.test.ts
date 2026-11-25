import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import { configFromRemote, DEFAULT_CONFIG } from "../src/config";
import { initFirebase } from "../src/firebase";
import { cacheKey } from "../src/cache";
import { bidA, bidB } from "./helpers";

describe("Remote Config — defaults in code equal the published template", () => {
  it("template defaults parse without problems and equal DEFAULT_CONFIG", () => {
    const t = JSON.parse(readFileSync(new URL("../../../remoteconfig.template.json", import.meta.url), "utf8")) as {
      parameters: Record<string, { defaultValue: { value: string } }>;
    };
    const values = Object.fromEntries(Object.entries(t.parameters).map(([k, v]) => [k, v.defaultValue.value]));
    const r = configFromRemote(values);
    expect(r.problems).toEqual([]);
    expect(r.config).toEqual(DEFAULT_CONFIG);
  });

  it("overrides apply, broken values keep defaults and are reported", () => {
    const r = configFromRemote({ compare_model: "gemini-3.8-flash", cloud_enabled: "false", cloud_confidence_threshold: "2", parse_mode: "magic" });
    expect(r.config.compare_model).toBe("gemini-3.8-flash");
    expect(r.config.cloud_enabled).toBe(false);
    expect(r.config.cloud_confidence_threshold).toBe(DEFAULT_CONFIG.cloud_confidence_threshold);
    expect(r.problems.sort()).toEqual(["cloud_confidence_threshold", "parse_mode"]);
  });
});

describe("Remote Config — defaults chosen by the core measurement", () => {
  it("on-device parsing defaults to tools with price words (A4)", () => {
    expect(DEFAULT_CONFIG.parse_mode).toBe("tools_span");
  });

  it("checking every price in the cloud is on by default (owner's decision 25.11), switchable off", () => {
    expect(DEFAULT_CONFIG.cloud_check_every_price).toBe(true);
    expect(configFromRemote({ cloud_check_every_price: "false" }).config.cloud_check_every_price).toBe(false);
  });

  it("switch values are read without regard to case, as in Swift", () => {
    expect(configFromRemote({ cloud_check_every_price: "TRUE" }).config.cloud_check_every_price).toBe(true);
    expect(configFromRemote({ cloud_enabled: "False" }).config.cloud_enabled).toBe(false);
  });

  it("checking every price can be switched on remotely; an unreadable value stays off", () => {
    expect(configFromRemote({ cloud_check_every_price: "true" }).config.cloud_check_every_price).toBe(true);
    const r = configFromRemote({ cloud_check_every_price: "yes" });
    expect(r.config.cloud_check_every_price).toBe(false);
    expect(r.problems).toEqual(["cloud_check_every_price"]);
  });
});

describe("Remote Config — model call timeouts", () => {
  it("defaults 8 s for the cloud check and 20 s for the on-device answer; bad values are reported", () => {
    expect(DEFAULT_CONFIG.cloud_timeout_ms).toBe(8000);
    expect(DEFAULT_CONFIG.device_timeout_ms).toBe(20000);
    expect(configFromRemote({ cloud_timeout_ms: "5000" }).config.cloud_timeout_ms).toBe(5000);
    expect(configFromRemote({ cloud_timeout_ms: "0", device_timeout_ms: "soon" }).problems.sort()).toEqual(["cloud_timeout_ms", "device_timeout_ms"]);
  });
});

describe("Remote Config — kill switch", () => {
  it("an unreadable cloud switch turns the cloud off", () => {
    const r = configFromRemote({ cloud_enabled: "0" });
    expect(r.config.cloud_enabled).toBe(false);
    expect(r.problems).toEqual(["cloud_enabled"]);
  });
});

describe("cache key", () => {
  it("is stable for the same bids and changes with the model", async () => {
    const k1 = await cacheKey(bidA, bidB, "m1");
    expect(await cacheKey(structuredClone(bidA), structuredClone(bidB), "m1")).toBe(k1);
    expect(await cacheKey(bidA, bidB, "m2")).not.toBe(k1);
    expect(k1).toMatch(/^[0-9a-f]{64}$/);
  });

  it("does not depend on line order", async () => {
    const shuffled = { ...bidA, lines: [...bidA.lines].reverse() };
    expect(await cacheKey(shuffled, bidB, "m")).toBe(await cacheKey(bidA, bidB, "m"));
  });
});

describe("App Check — debug provider in development", () => {
  const webConfig = { apiKey: "k", appId: "1:1:web:1", projectId: "p" };

  it("sets the debug flag before App Check starts, then starts it with the site key", () => {
    const g = globalThis as { FIREBASE_APPCHECK_DEBUG_TOKEN?: unknown };
    delete g.FIREBASE_APPCHECK_DEBUG_TOKEN;
    const seen: unknown[] = [];
    const startAppCheck = vi.fn((_app: unknown, siteKey: string) => {
      seen.push(g.FIREBASE_APPCHECK_DEBUG_TOKEN, siteKey);
      return { kind: "appcheck" };
    });
    const r = initFirebase(webConfig, { appCheck: { siteKey: "site", debug: true } }, { isBrowser: true, startAppCheck, name: "t1" });
    expect(seen).toEqual([true, "site"]);
    expect(r.appCheck).toEqual({ kind: "appcheck" });
    delete g.FIREBASE_APPCHECK_DEBUG_TOKEN;
  });

  it("outside a browser it does not start App Check and says why", () => {
    const startAppCheck = vi.fn();
    const r = initFirebase(webConfig, { appCheck: { siteKey: "site", debug: true } }, { isBrowser: false, startAppCheck, name: "t2" });
    expect(startAppCheck).not.toHaveBeenCalled();
    expect(r.appCheck).toBeNull();
    expect(r.notes).toContain("App Check needs a browser; not started");
  });
});
