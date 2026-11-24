// Confirmation email to one contractor: "this is what I heard". The cloud model writes the prose with
// placeholders ({{L1}}, {{L2}}, …, {{TOTAL}}) and never sees or writes an amount; code fills each placeholder
// with the bid's own figure for that line. Any digit, dollar sign or spoken number from the model, an unknown
// placeholder, or a missing total → a plain template built by code.
import { Schema } from "firebase/ai";
import type { JsonModel } from "./model";
import { formatCents, toCents } from "./money";
import { spokenAmounts } from "./normalize";
import { Email, type CloudBid, type Comparison } from "./schemas";

export const EMAIL_SYSTEM = `You write a short, friendly confirmation email from a homeowner to a contractor after a walkthrough.
List what the homeowner heard. Write every amount ONLY as the placeholder given for that line ({{L1}}, {{L2}}, ...) and the total as {{TOTAL}}.
Never write digits, dollar signs or numbers in words. Include {{TOTAL}}. Ask about the listed open questions.
Plain text, no markdown, under 160 words. Do not add prices, dates or promises.`;

export const emailSchema = Schema.object({ properties: { subject: Schema.string(), body: Schema.string() } });

export interface EmailResult {
  email: Email;
  verified: boolean;
  fallback: boolean;
  problems: string[];
}

const unitWords: Record<string, string> = { "sq ft": " a sq ft", ft: " a foot", each: " each", hour: " an hour", lump: "" };

/** Every "$1,234.56" in the text, in cents. */
export function moneyAmountsIn(text: string): number[] {
  return [...text.matchAll(/\$\s?(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{2}))?/g)].map((m) => Number(m[1]!.replace(/,/g, "")) * 100 + Number(m[2] ?? 0));
}

/** The figure for one line, written by code: "$4,200", "$12.50 a sq ft × 85 = $1,062.50". */
function amountText(l: CloudBid["lines"][number]): string {
  if (l.unit === "lump") return formatCents(l.total_cents ?? toCents(l.price));
  const rate = `${formatCents(toCents(l.price))}${unitWords[l.unit]}`;
  if (l.total_cents === undefined) return `${rate} (quantity not said)`;
  return `${rate}${l.qty ? ` × ${l.qty}` : ""} = ${formatCents(l.total_cents)}`;
}

function openQuestions(side: "A" | "B", c: Comparison): string[] {
  return c.rows.filter((r) => r.missing_in === side).map((r) => `Is ${r.item} included?`);
}

function template(bid: CloudBid, questions: string[]): Email {
  const lines = bid.lines.map((l) => `- ${l.item}: ${amountText(l)}`).join("\n");
  const ask = questions.length ? `\n\nCould you also confirm:\n${questions.map((q) => `- ${q}`).join("\n")}` : "";
  return {
    subject: "Confirming what we discussed at the walkthrough",
    body: `Hi,\n\nThanks for walking through the job. This is what I heard:\n${lines}\nTotal: ${formatCents(bid.total_cents)}${ask}\n\nPlease let me know if anything is off.\n\nThanks`,
  };
}

const PLACEHOLDER = /\{\{[^{}]*\}\}/g;

/** Problems with model text: anything that could be a number written by the model, or an unknown placeholder. */
function checkText(text: string, known: Set<string>): string[] {
  const problems: string[] = [];
  for (const p of text.match(PLACEHOLDER) ?? []) if (!known.has(p)) problems.push(`unknown placeholder ${p}`);
  const stripped = text.replace(PLACEHOLDER, " ");
  if (/[0-9$]/.test(stripped)) problems.push("model wrote a number");
  // Small counts in prose ("one quick question") are fine; anything from ten up reads as an amount.
  else if (spokenAmounts(stripped).some((a) => a.value >= 10)) problems.push("model wrote a number in words");
  return problems;
}

export async function draftConfirmationEmail(side: "A" | "B", bid: CloudBid, comparison: Comparison, deps: { model: JsonModel }): Promise<EmailResult> {
  const questions = openQuestions(side, comparison);
  const fill = new Map<string, string>(bid.lines.map((l, i) => [`{{L${i + 1}}}`, amountText(l)]));
  fill.set("{{TOTAL}}", formatCents(bid.total_cents));
  const known = new Set(fill.keys());

  const prompt = `Lines heard (placeholder: item):\n${bid.lines.map((l, i) => `- {{L${i + 1}}}: ${l.item}`).join("\n")}\nTotal: {{TOTAL}}\n\nOpen questions:\n${
    questions.length ? questions.map((q) => `- ${q}`).join("\n") : "- none"
  }`;

  const problems: string[] = [];
  try {
    const res = await deps.model.generateJson(prompt, emailSchema, EMAIL_SYSTEM);
    const parsed = Email.safeParse(res.json);
    if (!parsed.success) {
      problems.push("model answer is not {subject, body}");
    } else {
      problems.push(...checkText(parsed.data.subject, known), ...checkText(parsed.data.body, known));
      if (!parsed.data.body.includes("{{TOTAL}}")) problems.push("total placeholder missing");
      if (problems.length === 0) {
        const put = (t: string) => t.replace(PLACEHOLDER, (p) => fill.get(p)!);
        return { email: { subject: put(parsed.data.subject), body: put(parsed.data.body) }, verified: true, fallback: false, problems };
      }
    }
  } catch (e) {
    problems.push(`model call failed: ${e instanceof Error ? e.message : String(e)}`);
  }
  return { email: template(bid, questions), verified: false, fallback: true, problems };
}
