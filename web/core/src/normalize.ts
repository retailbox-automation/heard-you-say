// Spoken price phrases → numbers. The language model only copies the price words out of a sentence;
// this code turns them into a number, so a sum on screen is never invented by the model.
// Mirrors ios/HeardYouSayCore/Sources/HYSCore/SpokenNumber.swift; both run shared/fixtures/spoken-numbers.json.

export type RateUnit = "lump" | "sq ft" | "ft" | "each" | "hour";
export type Measure = "ft" | "sq ft" | "time";

export interface SpokenAmount {
  value: number;
  /** Price basis said right after the number ("a foot", "each", "an hour"); null for a plain amount. */
  unit: RateUnit | null;
  /** Set when the number is a measured quantity ("150 feet", "800 square feet") or a duration ("3 day job"). */
  measure: Measure | null;
  /** Both ends of "five to six thousand" / "between twelve and fifteen hundred". */
  range: boolean;
  /** Character offsets of the number words in the original text. */
  start: number;
  end: number;
}

interface Tok {
  t: string;
  start: number;
  end: number;
}

const UNITS: Record<string, number> = {
  zero: 0, one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10,
  eleven: 11, twelve: 12, thirteen: 13, fourteen: 14, fifteen: 15, sixteen: 16, seventeen: 17, eighteen: 18, nineteen: 19,
};
const TENS: Record<string, number> = { twenty: 20, thirty: 30, forty: 40, fifty: 50, sixty: 60, seventy: 70, eighty: 80, ninety: 90 };
const EACH_NOUNS = new Set(["piece", "door", "window", "can", "fixture", "light", "outlet", "unit", "opening", "box", "sheet", "panel", "head", "post", "pop"]);
const NUMBER_TOKEN = String.raw`\$?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?k?`;
const DIGITS = new RegExp(`^${NUMBER_TOKEN}$`);

function tokenize(text: string): Tok[] {
  const out: Tok[] = [];
  const re = new RegExp(`${NUMBER_TOKEN}|[a-z']+|[.,;:!?…/]`, "gi");
  for (let m = re.exec(text); m; m = re.exec(text)) {
    out.push({ t: m[0].toLowerCase(), start: m.index, end: m.index + m[0].length });
  }
  return out;
}

function digitValue(t: string): number | null {
  if (!DIGITS.test(t)) return null;
  let s = t.replace(/^\$/, "");
  let mult = 1;
  if (s.endsWith("k")) {
    mult = 1000;
    s = s.slice(0, -1);
  }
  const v = Number(s.replace(/,/g, ""));
  return Number.isFinite(v) ? v * mult : null;
}

const round2 = (v: number) => Math.round(v * 100) / 100;

type Reading =
  | { kind: "value"; value: number; next: number }
  | { kind: "pair"; a: number; b: number; next: number }; // "twelve fifty": 1250, or 12.50 for a per-foot rate

class Parser {
  constructor(private readonly toks: Tok[]) {}

  private tok(i: number): string | undefined {
    return this.toks[i]?.t;
  }

  /** A number below 100 written in words: "forty-two", "twelve". */
  private small(i: number): { v: number; next: number } | null {
    const w = this.tok(i);
    if (w === undefined) return null;
    if (w in TENS) {
      const u = this.tok(i + 1);
      if (u !== undefined && u in UNITS && UNITS[u]! > 0 && UNITS[u]! < 10) return { v: TENS[w]! + UNITS[u]!, next: i + 2 };
      return { v: TENS[w]!, next: i + 1 };
    }
    if (w in UNITS) return { v: UNITS[w]!, next: i + 1 };
    return null;
  }

  private isFraction(i: number): number | null {
    // "and a half" / "and a quarter"
    if (this.tok(i) === "and" && this.tok(i + 1) === "a") {
      if (this.tok(i + 2) === "half") return 0.5;
      if (this.tok(i + 2) === "quarter") return 0.25;
    }
    return null;
  }

  private thousandWord(i: number): boolean {
    const w = this.tok(i);
    return w === "grand" || w === "k" || w === "large" || w === "thousand";
  }

  /** Dollars-and-cents tail after "buck(s)" / "dollar(s)". */
  private moneyTail(dollars: number, i: number): { value: number; next: number } {
    let j = i;
    const frac = this.isFraction(j);
    if (frac !== null) return { value: dollars + frac, next: j + 3 };
    if (this.tok(j) === "and") {
      const c = this.small(j + 1);
      if (c && (this.tok(c.next) === "cents" || this.tok(c.next) === "cent")) return { value: round2(dollars + c.v / 100), next: c.next + 1 };
      return { value: dollars, next: j };
    }
    const c = this.small(j);
    if (c && c.v >= 10) {
      j = c.next;
      if (this.tok(j) === "cents" || this.tok(j) === "cent") j++;
      return { value: round2(dollars + c.v / 100), next: j };
    }
    return { value: dollars, next: j };
  }

  private isDollarWord(i: number): boolean {
    const w = this.tok(i);
    return w === "buck" || w === "bucks" || w === "dollar" || w === "dollars";
  }

  /** Reads one spoken amount starting at token i, or null if no number starts here. */
  read(i: number): Reading | null {
    const w = this.tok(i);
    if (w === undefined) return null;

    const dv = digitValue(w);
    if (dv !== null) {
      let v = dv;
      let j = i + 1;
      // "4 point 5 grand", "12 point 5" (speech-to-text writes the digit, keeps the word)
      const d = this.tok(j + 1);
      if (this.tok(j) === "point" && d !== undefined) {
        if (d in UNITS && UNITS[d]! < 10) {
          v = round2(v + UNITS[d]! / 10);
          j += 2;
        } else if (/^\d$/.test(d)) {
          v = round2(v + Number(d) / 10);
          j += 2;
        }
      }
      if (this.thousandWord(j)) {
        v *= 1000;
        j++;
      } else if (this.tok(j) === "hundred") {
        v *= 100;
        j++;
      }
      if (this.isDollarWord(j)) j++;
      return { kind: "value", value: v, next: j };
    }

    if (w === "half" && this.tok(i + 1) === "a" && this.thousandWord(i + 2)) return { kind: "value", value: 500, next: i + 3 };

    if (w === "a" || w === "an") {
      const n = this.tok(i + 1);
      if (n === "grand" || n === "k") {
        const frac = this.isFraction(i + 2);
        return frac !== null ? { kind: "value", value: 1000 + frac * 1000, next: i + 5 } : { kind: "value", value: 1000, next: i + 2 };
      }
      if (n === "buck" || n === "dollar") {
        const m = this.moneyTail(1, i + 2);
        return { kind: "value", value: m.value, next: m.next };
      }
      if (n === "hundred" || n === "thousand") return this.cardinal(i + 1, 1);
      return null;
    }

    const s = this.small(i);
    if (!s) return null;
    return this.cardinal(s.next, s.v);
  }

  /** Continues a number whose first part (below 100) is already read; `j` points after it. */
  private cardinal(j: number, first: number): Reading {
    let total = 0;
    let cur = first;
    let scaled = false;
    for (;;) {
      const w = this.tok(j);
      if (w === "hundred") {
        cur *= 100;
        scaled = true;
        j++;
        // "a hundred and a quarter" = 125 (as the contractors in the measured set mean it)
        const hf = this.isFraction(j);
        if (hf !== null) {
          cur += hf * 100;
          j += 3;
          continue;
        }
        if (this.tok(j) === "and" && this.small(j + 1)) j++;
        const r = this.small(j);
        if (r) {
          cur += r.v;
          j = r.next;
        }
        continue;
      }
      if (w === "thousand") {
        total += cur * 1000;
        cur = 0;
        scaled = true;
        j++;
        if (this.tok(j) === "and" && this.small(j + 1)) j++; // "two thousand and fifty"
        const r = this.small(j);
        if (r) {
          j = r.next;
          if (this.tok(j) === "hundred") {
            cur = r.v * 100;
            j++;
            const r2 = this.small(j);
            if (r2) {
              cur += r2.v;
              j = r2.next;
            }
          } else cur = r.v;
        }
        continue;
      }
      break;
    }
    let value = total + cur;

    // "four point five grand", "twelve point five"
    if (!scaled && this.tok(j) === "point") {
      const d = this.tok(j + 1);
      if (d !== undefined && d in UNITS && UNITS[d]! < 10) {
        value = round2(value + UNITS[d]! / 10);
        j += 2;
      }
    }
    // "three and a quarter", "two and a half grand"
    const frac = this.isFraction(j);
    if (frac !== null && !scaled) {
      value += frac;
      j += 3;
    }
    if (this.tok(j) === "grand" || this.tok(j) === "k" || this.tok(j) === "large") {
      value *= 1000;
      j++;
      const f2 = this.isFraction(j);
      if (f2 !== null) {
        value += f2 * 1000;
        j += 3;
      }
      if (this.isDollarWord(j)) j++;
      return { kind: "value", value, next: j };
    }
    if (this.isDollarWord(j)) {
      const m = this.moneyTail(value, j + 1);
      return { kind: "value", value: m.value, next: m.next };
    }
    // Colloquial pairs: "twelve fifty", "one-ninety", "eighteen-five".
    if (!scaled && Number.isInteger(value) && value >= 1 && value < 100) {
      const b = this.small(j);
      if (b) {
        let next = b.next;
        if (this.isDollarWord(next)) next++;
        if (b.v >= 10) return { kind: "pair", a: value, b: b.v, next };
        return { kind: "value", value: value * 1000 + b.v * 100, next };
      }
    }
    return { kind: "value", value, next: j };
  }
}

function resolve(r: Reading, unit: RateUnit | null): number {
  if (r.kind === "value") return round2(r.value);
  return unit === "ft" || unit === "sq ft" ? round2(r.a + r.b / 100) : r.a * 100 + r.b;
}

/** Price basis or measure said right after a number. */
function lookahead(toks: Tok[], i: number): { unit: RateUnit | null; measure: Measure | null } {
  const t = (k: number) => toks[i + k]?.t;
  const per = (w: string | undefined) => w === "a" || w === "an" || w === "per" || w === "/";
  if (t(0) === "afoot") return { unit: "ft", measure: null };
  if (t(0) === "each" || t(0) === "apiece") return { unit: "each", measure: null };
  if (per(t(0))) {
    let k = 1;
    if (t(k) === "linear" || t(k) === "lineal" || t(k) === "running") k++;
    if (t(k) === "foot" || t(k) === "ft") return { unit: "ft", measure: null };
    if (t(1) === "square" || t(1) === "sq") return { unit: "sq ft", measure: null };
    if (t(1) === "hour" || t(1) === "hr") return { unit: "hour", measure: null };
    if (t(1) !== undefined && EACH_NOUNS.has(t(1)!)) return { unit: "each", measure: null };
  }
  if (["day", "days", "week", "weeks", "month", "months", "year", "years", "hours", "minutes"].includes(t(0) ?? "")) return { unit: null, measure: "time" };
  if (t(0) === "square" || t(0) === "sq") return { unit: null, measure: "sq ft" };
  let k = 0;
  if (t(0) === "linear" || t(0) === "lineal") k = 1;
  if (t(k) === "feet" || t(k) === "ft" || t(k) === "foot") return { unit: null, measure: "ft" };
  return { unit: null, measure: null };
}

interface Found {
  amount: SpokenAmount;
  first: number; // token index range
  last: number;
}

/** Words before a bare "one" that make it a pronoun ("pick one", "the other one"). */
const PRONOUN_ONE_BEFORE = new Set(["pick", "choose", "that", "this", "which", "each", "every", "any", "another", "other", "the"]);

function scan(text: string, unitHint: RateUnit | null): Found[] {
  const toks = tokenize(text);
  const p = new Parser(toks);
  const found: Found[] = [];
  let i = 0;
  while (i < toks.length) {
    const r = p.read(i);
    if (!r) {
      i++;
      continue;
    }
    // "pick one", "that one", "one of the fans": the pronoun, not a price.
    if (r.kind === "value" && r.value === 1 && r.next === i + 1 && toks[i]!.t === "one" &&
        ((i > 0 && PRONOUN_ONE_BEFORE.has(toks[i - 1]!.t)) || toks[r.next]?.t === "of")) {
      i = r.next;
      continue;
    }
    const la = lookahead(toks, r.next);
    const unit = la.unit ?? unitHint;
    found.push({
      amount: { value: resolve(r, unit), unit: la.unit, measure: la.measure, range: false, start: toks[i]!.start, end: toks[r.next - 1]!.end },
      first: i,
      last: r.next - 1,
    });
    i = r.next;
  }
  // Ranges: "five to six thousand", "between twelve and fifteen hundred", "8 or 9 hundred".
  for (let k = 0; k + 1 < found.length; k++) {
    const a = found[k]!;
    const b = found[k + 1]!;
    const between = toks.slice(a.last + 1, b.first).map((x) => x.t);
    const sep = between.length === 1 ? between[0] : undefined;
    const saidBetween = toks.slice(Math.max(0, a.first - 2), a.first).some((x) => x.t === "between");
    if (!(sep === "to" || sep === "or" || (sep === "and" && saidBetween))) continue;
    a.amount.range = b.amount.range = true;
    const av = a.amount.value;
    const bv = b.amount.value;
    if (Number.isInteger(av) && av > 0 && av * 10 <= bv) {
      let scale = 1;
      while (av * scale * 10 <= bv) scale *= 10;
      a.amount.value = av * scale;
    }
    a.amount.unit ??= b.amount.unit;
    a.amount.measure ??= b.amount.measure;
  }
  return found;
}

/** Every spoken amount in a sentence, in order. */
export function spokenAmounts(text: string): SpokenAmount[] {
  return scan(text, null).map((f) => f.amount);
}

/**
 * The final amount inside the price words a model copied out of a sentence ("eight-fifty",
 * "two-fifty... no, two and a quarter"). `unit` is the price basis the model chose; it decides
 * whether "eight-fifty" means $850 or $8.50 a foot. Returns null when the words hold no number.
 */
export function amountFromWords(words: string, unit: RateUnit | null = null): number | null {
  const found = scan(words, unit);
  const last = found[found.length - 1];
  return last ? last.amount.value : null;
}
