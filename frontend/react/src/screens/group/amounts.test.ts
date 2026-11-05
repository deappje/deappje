import { describe, expect, it } from "vitest";
import { amountValue, decimals, formatAmount, parseAmount } from "./amounts";
import { dayOf, dayValue, minuteOf, minuteValue } from "./dates";

describe("amounts", () => {
  it("knows a currency's minor unit, and takes two decimals for a code it does not know", () => {
    expect([decimals("EUR"), decimals("JPY"), decimals("KWD"), decimals("???")]).toEqual([2, 0, 3, 2]);
  });

  it("reads what a person types into minor units, with a point or a comma", () => {
    expect(parseAmount("30", "EUR")).toBe(3000);
    expect(parseAmount("12.5", "EUR")).toBe(1250);
    expect(parseAmount(" 12,50 ", "EUR")).toBe(1250);
    expect(parseAmount("0.07", "EUR")).toBe(7);
    expect(parseAmount("19.99", "EUR")).toBe(1999);
    expect(parseAmount("1500", "JPY")).toBe(1500);
    expect(parseAmount("1.234", "KWD")).toBe(1234);
  });

  it("takes nothing that is no amount", () => {
    for (const text of ["", "abc", "-5", "1.2.3", "1e3", "12 euro", "."]) expect(parseAmount(text, "EUR"), text).toBeUndefined();
  });

  it("shows minor units in the currency's notation and gives a form field its digits", () => {
    expect(formatAmount(3000, "EUR", "en-US")).toBe("€30.00");
    expect(formatAmount(1500, "JPY", "en-US")).toBe("¥1,500");
    expect(formatAmount(1250, "EUR", "nl-NL")).toMatch(/^€\s12,50$/);
    expect(amountValue(3000, "EUR")).toBe("30.00");
    expect(amountValue(7, "EUR")).toBe("0.07");
    expect(amountValue(1500, "JPY")).toBe("1500");
    for (const minor of [1, 99, 100, 123456]) expect(parseAmount(amountValue(minor, "EUR"), "EUR")).toBe(minor);
  });
});

describe("dates", () => {
  it("keeps a day as its midnight UTC, whatever the time zone", () => {
    expect(dayOf("2026-12-24")).toBe(Date.UTC(2026, 11, 24));
    expect(dayValue(Date.UTC(2026, 11, 24))).toBe("2026-12-24");
    expect(dayValue(Date.UTC(2026, 11, 24, 23, 59))).toBe("2026-12-24");
    expect(dayOf("")).toBeUndefined();
    expect(dayValue(undefined)).toBe("");
  });

  it("keeps a moment as the browser's local time says it", () => {
    const ms = new Date(2026, 11, 24, 18, 5).getTime();
    expect(minuteValue(ms)).toBe("2026-12-24T18:05");
    expect(minuteOf("2026-12-24T18:05")).toBe(ms);
    expect(minuteOf("")).toBeUndefined();
  });
});
