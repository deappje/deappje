// Money as the objects hold it, minor units of a currency, and as a
// person types and reads it. Only the notation is the shell's: what is
// owed is the core's.

/** How many decimals the currency's minor unit is: 2 for EUR, 0 for JPY; 2 for a code the browser does not know. */
export function decimals(currency: string): number {
  try {
    return new Intl.NumberFormat("en", { style: "currency", currency }).resolvedOptions().maximumFractionDigits ?? 2;
  } catch {
    return 2;
  }
}

/** An amount in minor units as a person reads it, in the browser's notation or the one named. */
export function formatAmount(minor: number, currency: string, locale?: string): string {
  const value = minor / 10 ** decimals(currency);
  try {
    return new Intl.NumberFormat(locale, { style: "currency", currency }).format(value);
  } catch {
    return `${value.toFixed(2)} ${currency}`;
  }
}

/** An amount in minor units as a form field holds it: digits and a point. */
export function amountValue(minor: number, currency: string): string {
  const d = decimals(currency);
  return (minor / 10 ** d).toFixed(d);
}

/** The minor units of what a person typed, with a point or a comma; nothing for what is no amount. */
export function parseAmount(text: string, currency: string): number | undefined {
  const typed = text.trim().replace(",", ".");
  if (!/^\d+(\.\d+)?$/.test(typed)) return undefined;
  const minor = Math.round(Number(typed) * 10 ** decimals(currency));
  return Number.isSafeInteger(minor) ? minor : undefined;
}
