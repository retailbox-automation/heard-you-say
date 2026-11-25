// Remote Config values with defaults in code. Keys and defaults equal remoteconfig.template.json and the
// Swift HYSConfig (tests on both sides read the template).

export interface PriceRange {
  min: number;
  max: number;
}

export interface HysConfig {
  parse_mode: "tools_span" | "generable_span";
  cloud_model: string;
  compare_model: string;
  cloud_enabled: boolean;
  /** The homeowner's "Check prices in the cloud" switch, default value. Off: sentence text is never sent. */
  cloud_check_every_price: boolean;
  cloud_confidence_threshold: number;
  /** The cloud check of one sentence may take this long before the device answer stands. */
  cloud_timeout_ms: number;
  /** The first (on-device or hybrid) answer may take this long. */
  device_timeout_ms: number;
  plausibility_rules: Record<"ft" | "sq ft" | "each" | "hour" | "lump", PriceRange> & { items: Record<string, Record<string, PriceRange>> };
}

export const DEFAULT_CONFIG: HysConfig = {
  parse_mode: "tools_span",
  cloud_model: "gemini-3.5-flash-lite",
  compare_model: "gemini-3.5-flash-lite",
  cloud_enabled: true,
  cloud_check_every_price: true,
  cloud_confidence_threshold: 0.6,
  cloud_timeout_ms: 8000,
  device_timeout_ms: 20000,
  plausibility_rules: {
    ft: { min: 0.5, max: 150 },
    "sq ft": { min: 0.5, max: 150 },
    each: { min: 0, max: 5000 },
    hour: { min: 15, max: 300 },
    lump: { min: 0, max: 250000 },
    // Cheap work by keyword: a ×100 speech error ("one-fifty a square foot" heard as "150") stays inside the
    // generic per-unit range, so these keys tighten it. Matching: see plausibility.ts.
    items: {
      paint: { "sq ft": { min: 0.3, max: 15 }, "ft": { min: 0.3, max: 15 } },
      primer: { "sq ft": { min: 0.3, max: 15 }, "ft": { min: 0.3, max: 15 } },
      stain: { "sq ft": { min: 0.3, max: 15 }, "ft": { min: 0.3, max: 15 } },
      baseboard: { "ft": { min: 0.5, max: 30 } },
      "base shoe": { "ft": { min: 0.5, max: 30 } },
      "quarter round": { "ft": { min: 0.5, max: 30 } },
      trim: { "ft": { min: 0.5, max: 30 } },
      molding: { "ft": { min: 0.5, max: 30 } },
      moulding: { "ft": { min: 0.5, max: 30 } },
      casing: { "ft": { min: 0.5, max: 30 } },
      caulk: { "ft": { min: 0.3, max: 15 } },
      underlayment: { "sq ft": { min: 0.1, max: 5 } },
      "house wrap": { "sq ft": { min: 0.1, max: 5 } },
      housewrap: { "sq ft": { min: 0.1, max: 5 } },
      insulation: { "sq ft": { min: 0.3, max: 10 } },
      sod: { "sq ft": { min: 0.2, max: 5 } },
      drywall: { "sq ft": { min: 0.5, max: 15 } },
    },
  },
};

const isRange = (v: unknown): v is PriceRange =>
  !!v && typeof v === "object" && typeof (v as PriceRange).min === "number" && typeof (v as PriceRange).max === "number";

/** Builds the config from Remote Config string values; unparsable values keep defaults and are reported. */
export function configFromRemote(values: Record<string, string>): { config: HysConfig; problems: string[] } {
  const config: HysConfig = structuredClone(DEFAULT_CONFIG);
  const problems: string[] = [];
  const v = values;
  if (v.parse_mode !== undefined) {
    if (v.parse_mode === "tools_span" || v.parse_mode === "generable_span") config.parse_mode = v.parse_mode;
    else problems.push("parse_mode");
  }
  for (const k of ["cloud_model", "compare_model"] as const) {
    if (v[k] !== undefined) {
      if (v[k]) config[k] = v[k];
      else problems.push(k);
    }
  }
  if (v.cloud_enabled !== undefined) {
    const b = v.cloud_enabled.toLowerCase(); // as in Swift
    if (b === "true" || b === "false") config.cloud_enabled = b === "true";
    else {
      config.cloud_enabled = false; // an unreadable kill switch fails closed
      problems.push("cloud_enabled");
    }
  }
  if (v.cloud_check_every_price !== undefined) {
    const b = v.cloud_check_every_price.toLowerCase();
    if (b === "true" || b === "false") {
      config.cloud_check_every_price = b === "true";
    } else {
      config.cloud_check_every_price = false; // unreadable: fails closed (off)
      problems.push("cloud_check_every_price");
    }
  }
  if (v.cloud_confidence_threshold !== undefined) {
    const d = Number(v.cloud_confidence_threshold);
    if (v.cloud_confidence_threshold.trim() !== "" && Number.isFinite(d) && d >= 0 && d <= 1) config.cloud_confidence_threshold = d;
    else problems.push("cloud_confidence_threshold");
  }
  for (const k of ["cloud_timeout_ms", "device_timeout_ms"] as const) {
    if (v[k] === undefined) continue;
    const ms = Number(v[k]);
    if (/^\d+$/.test(v[k]) && ms > 0 && ms <= 120000) config[k] = ms;
    else problems.push(k);
  }
  if (v.plausibility_rules !== undefined) {
    try {
      const r = JSON.parse(v.plausibility_rules) as Record<string, unknown>;
      const units = ["ft", "sq ft", "each", "hour", "lump"] as const;
      if (!units.every((u) => isRange(r[u]))) throw new Error("bad ranges");
      config.plausibility_rules = { ...(r as HysConfig["plausibility_rules"]), items: (r.items as HysConfig["plausibility_rules"]["items"]) ?? {} };
    } catch {
      problems.push("plausibility_rules");
    }
  }
  return { config, problems };
}
