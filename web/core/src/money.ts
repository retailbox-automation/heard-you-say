import type { LineItem } from "./schemas";

/** "$4,200", "$8.50", "$1,062.50" — whole dollars without cents, same as the phone (Swift `Money.format`). */
export function formatCents(cents: number): string {
  const neg = cents < 0;
  const a = Math.abs(Math.round(cents));
  const dollars = Math.floor(a / 100);
  const rest = a % 100;
  const grouped = dollars.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  const s = rest === 0 ? `$${grouped}` : `$${grouped}.${rest.toString().padStart(2, "0")}`;
  return neg ? `-${s}` : s;
}

export const toCents = (dollars: number) => Math.round(dollars * 100);

/** Line total in cents; undefined for a rate whose quantity was not said. */
export function lineTotalCents(l: Pick<LineItem, "unit" | "price" | "qty">): number | undefined {
  if (l.unit === "lump") return toCents(l.price);
  if (l.qty === null || l.qty === undefined) return undefined;
  return Math.round(l.price * 100 * l.qty);
}
