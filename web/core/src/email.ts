// Confirmation email to one contractor: "this is what I heard". The cloud model writes the prose; code
// checks that every dollar amount in it is one of the bid's own amounts and that the total is there.
// Anything else → a plain template built by code.
import { Schema } from "firebase/ai";
import type { JsonModel } from "./model";
import { formatCents, toCents } from "./money";
import { Email, type CloudBid, type Comparison } from "./schemas";

export const EMAIL_SYSTEM = `You write a short, friendly confirmation email from a homeowner to a contractor after a walkthrough.
List what the homeowner heard, using ONLY the dollar amounts given, written exactly as given. Include the total.
Ask about the listed open questions. Plain text, no markdown, under 160 words. Do not add prices, dates or promises.`;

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

function describeLine(l: CloudBid["lines"][number]): string {
  const rate = l.unit === "lump" ? "" : `${formatCents(toCents(l.price))}${unitWords[l.unit]}${l.qty ? ` × ${l.qty}` : ""} = `;
  const total = l.total_cents === undefined ? "quantity not said" : formatCents(l.total_cents);
  return `${l.item}: ${rate}${total}`;
}

function openQuestions(side: "A" | "B", c: Comparison): string[] {
  return c.rows.filter((r) => r.missing_in === side).map((r) => `Is ${r.item} included?`);
}

function template(bid: CloudBid, questions: string[]): Email {
  const lines = bid.lines.map((l) => `- ${describeLine(l)}`).join("\n");
  const ask = questions.length ? `\n\nCould you also confirm:\n${questions.map((q) => `- ${q}`).join("\n")}` : "";
  return {
    subject: "Confirming what we discussed at the walkthrough",
    body: `Hi,\n\nThanks for walking through the job. This is what I heard:\n${lines}\nTotal: ${formatCents(bid.total_cents)}${ask}\n\nPlease let me know if anything is off.\n\nThanks`,
  };
}

export async function draftConfirmationEmail(side: "A" | "B", bid: CloudBid, comparison: Comparison, deps: { model: JsonModel }): Promise<EmailResult> {
  const questions = openQuestions(side, comparison);
  const allowed = new Set<number>([bid.total_cents]);
  for (const l of bid.lines) {
    allowed.add(toCents(l.price));
    if (l.total_cents !== undefined) allowed.add(l.total_cents);
  }
  const prompt = `Lines heard:\n${bid.lines.map((l) => `- ${describeLine(l)}`).join("\n")}\nTotal: ${formatCents(bid.total_cents)}\n\nOpen questions:\n${
    questions.length ? questions.map((q) => `- ${q}`).join("\n") : "- none"
  }`;

  const problems: string[] = [];
  try {
    const res = await deps.model.generateJson(prompt, emailSchema, EMAIL_SYSTEM);
    const parsed = Email.safeParse(res.json);
    if (!parsed.success) {
      problems.push("model answer is not {subject, body}");
    } else {
      for (const c of moneyAmountsIn(parsed.data.body)) {
        if (!allowed.has(c)) problems.push(`amount ${formatCents(c)} is not in the bid`);
      }
      if (!moneyAmountsIn(parsed.data.body).includes(bid.total_cents)) problems.push(`total ${formatCents(bid.total_cents)} missing`);
      if (problems.length === 0) return { email: parsed.data, verified: true, fallback: false, problems };
    }
  } catch (e) {
    problems.push(`model call failed: ${e instanceof Error ? e.message : String(e)}`);
  }
  return { email: template(bid, questions), verified: false, fallback: true, problems };
}
