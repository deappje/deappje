import { describe, expect, it } from "vitest";
import type { CalendarEntry } from "../../core";
import { entryTitle, ics } from "./ics";

// The calendar file: the entries are written out as the core hands them
// over; the file's own rules are what is tested.

function entry(over: Partial<CalendarEntry>): CalendarEntry {
  return { key: "k", kind: "event", object_id: "o", title: "Dinner", all_day: false, starts_ms: Date.UTC(2026, 10, 14, 18), ends_ms: Date.UTC(2026, 10, 14, 20), first_day: "2026-11-14", last_day: "2026-11-14", location: "", yearly: false, ...over };
}

const STAMP = Date.UTC(2026, 10, 6, 9, 30, 15);

describe("the calendar file", () => {
  it("writes a timed entry as its two instants in UTC, its key the UID", () => {
    const file = ics([entry({ key: "1b4e28ba-2fa1-11d2-883f-0016d3cca427", location: "The Pub", geo: { lat: 52.37, lng: 4.9 } })], "Family", STAMP);
    expect(file.split("\r\n")).toEqual([
      "BEGIN:VCALENDAR",
      "VERSION:2.0",
      "PRODID:-//deappje//web//EN",
      "CALSCALE:GREGORIAN",
      "X-WR-CALNAME:Family",
      "BEGIN:VEVENT",
      "UID:1b4e28ba-2fa1-11d2-883f-0016d3cca427",
      "DTSTAMP:20261106T093015Z",
      "DTSTART:20261114T180000Z",
      "DTEND:20261114T200000Z",
      "SUMMARY:Dinner",
      "LOCATION:The Pub",
      "GEO:52.37;4.9",
      "END:VEVENT",
      "END:VCALENDAR",
      "",
    ]);
  });

  it("writes an all-day entry as its days, ending on the day after its last", () => {
    const one = ics([entry({ key: "a@2026", all_day: true, first_day: "2026-11-05", last_day: "2026-11-05", yearly: true, years: 36, kind: "birthday", title: "Anna" })], "Family", STAMP);
    expect(one).toContain("UID:a@2026\r\n");
    expect(one).toContain("DTSTART;VALUE=DATE:20261105\r\nDTEND;VALUE=DATE:20261106\r\n");
    expect(one).toContain("SUMMARY:Anna's birthday\r\n");
    const four = ics([entry({ all_day: true, first_day: "2026-12-29", last_day: "2027-01-01" })], "Family", STAMP);
    expect(four).toContain("DTSTART;VALUE=DATE:20261229\r\nDTEND;VALUE=DATE:20270102\r\n");
    // The last day of February, in a leap year and not.
    expect(ics([entry({ all_day: true, first_day: "2028-02-29", last_day: "2028-02-29" })], "x", STAMP)).toContain("DTEND;VALUE=DATE:20280301");
    expect(ics([entry({ all_day: true, first_day: "2027-02-28", last_day: "2027-02-28" })], "x", STAMP)).toContain("DTEND;VALUE=DATE:20270301");
  });

  it("escapes what a member wrote and folds a long line at 75 octets", () => {
    const file = ics([entry({ title: "Dinner; drinks, then\nhome \\ bed", location: `${"ü".repeat(40)} end` })], "A, B; C", STAMP);
    expect(file).toContain("X-WR-CALNAME:A\\, B\; C\r\n");
    expect(file).toContain("SUMMARY:Dinner\; drinks\\, then\\nhome \\\\ bed\r\n");
    const lines = file.split("\r\n");
    for (const line of lines) expect(new TextEncoder().encode(line).length).toBeLessThanOrEqual(75);
    // Unfolded, the long line is whole again, no character cut in two.
    expect(file.replace(/\r\n /g, "")).toContain(`LOCATION:${"ü".repeat(40)} end\r\n`);
    expect(lines.filter((l) => l.startsWith(" "))).toHaveLength(1);
  });

  it("is a calendar with nothing in it for no entries", () => {
    expect(ics([], "Empty", STAMP)).toBe("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//deappje//web//EN\r\nCALSCALE:GREGORIAN\r\nX-WR-CALNAME:Empty\r\nEND:VCALENDAR\r\n");
    expect(entryTitle(entry({}))).toBe("Dinner");
  });
});
