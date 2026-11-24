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
  plausibility_rules: Record<"ft" | "sq ft" | "each" | "hour" | "lump", PriceRange> & { items: Record<string, Record<string, PriceRange>> };
}

export const DEFAULT_CONFIG: HysConfig = {
  parse_mode: "tools_span",
  cloud_model: "gemini-3.5-flash-lite",
  compare_model: "gemini-3.5-flash-lite",
  cloud_enabled: true,
  cloud_check_every_price: false,
  cloud_confidence_threshold: 0.6,
  plausibility_rules: {
    ft: { min: 0.5, max: 150 },
    "sq ft": { min: 0.5, max: 150 },
    each: { min: 0, max: 20000 },
    hour: { min: 15, max: 300 },
    lump: { min: 0, max: 250000 },
    items: {},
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
    if (v.cloud_enabled === "true" || v.cloud_enabled === "false") config.cloud_enabled = v.cloud_enabled === "true";
    else {
      config.cloud_enabled = false; // an unreadable kill switch fails closed
      problems.push("cloud_enabled");
    }
  }
  if (v.cloud_check_every_price !== undefined) {
    if (v.cloud_check_every_price === "true" || v.cloud_check_every_price === "false") {
      config.cloud_check_every_price = v.cloud_check_every_price === "true";
    } else {
      config.cloud_check_every_price = false; // unreadable: stays off
      problems.push("cloud_check_every_price");
    }
  }
  if (v.cloud_confidence_threshold !== undefined) {
    const d = Number(v.cloud_confidence_threshold);
    if (v.cloud_confidence_threshold.trim() !== "" && Number.isFinite(d) && d >= 0 && d <= 1) config.cloud_confidence_threshold = d;
    else problems.push("cloud_confidence_threshold");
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
