import type { CalendarEntry } from "../../core";
import { DAY } from "./dates";

// The calendar as a file (RFC 5545), for a person's own calendar: the
// browser's half of what the phones do by mirroring. The entries are the
// core's (`calendar()`), one VEVENT each, the entry's `key` its UID, so
// the same entry is the same event wherever it is imported again.

/** What an entry is called: an event's title; a birthday by whose it is. */
export function entryTitle(entry: CalendarEntry): string {
  return entry.kind === "birthday" ? `${entry.title}'s birthday` : entry.title;
}

/** Text as a calendar file takes it: its own separators escaped. */
function text(value: string): string {
  return value.replace(/\\/g, "\\\\").replace(/;/g, "\;").replace(/,/g, "\\,").replace(/\r?\n/g, "\\n");
}

/** A line of at most 75 octets, the rest on lines that begin with a space. */
function fold(line: string): string {
  const bytes = new TextEncoder().encode(line);
  if (bytes.length <= 75) return line;
  const parts: string[] = [];
  let part = "";
  let size = 0;
  for (const char of line) {
    const width = new TextEncoder().encode(char).length;
    // A continuation line spends one octet on its leading space.
    if (size + width > (parts.length === 0 ? 75 : 74)) {
      parts.push(part);
      part = "";
      size = 0;
    }
    part += char;
    size += width;
  }
  parts.push(part);
  return parts.join("\r\n ");
}

/** A day, `YYYY-MM-DD`, as a calendar file writes it. */
function date(day: string): string {
  return day.replace(/-/g, "");
}

/** An instant as a calendar file writes it, in UTC. */
function instant(ms: number): string {
  return `${new Date(ms).toISOString().slice(0, 19).replace(/[-:]/g, "")}Z`;
}

/**
 * The entries as an iCalendar file. An all-day entry is its days: it
 * starts on its first and ends, as a calendar file counts, on the day
 * after its last. A timed one is its two instants. A yearly entry comes
 * as the occurrences the core named, each its own event: the file holds
 * what the screen shows, no rule of its own.
 */
export function ics(entries: CalendarEntry[], calendar: string, stampMs: number): string {
  const lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//deappje//web//EN", "CALSCALE:GREGORIAN", `X-WR-CALNAME:${text(calendar)}`];
  for (const entry of entries) {
    lines.push("BEGIN:VEVENT", `UID:${entry.key}`, `DTSTAMP:${instant(stampMs)}`);
    if (entry.all_day) {
      const after = new Date(Date.parse(`${entry.last_day}T00:00:00Z`) + DAY).toISOString().slice(0, 10);
      lines.push(`DTSTART;VALUE=DATE:${date(entry.first_day)}`, `DTEND;VALUE=DATE:${date(after)}`);
    } else {
      lines.push(`DTSTART:${instant(entry.starts_ms)}`, `DTEND:${instant(entry.ends_ms)}`);
    }
    lines.push(`SUMMARY:${text(entryTitle(entry))}`);
    if (entry.location) lines.push(`LOCATION:${text(entry.location)}`);
    if (entry.geo) lines.push(`GEO:${entry.geo.lat};${entry.geo.lng}`);
    lines.push("END:VEVENT");
  }
  lines.push("END:VCALENDAR");
  return `${lines.map(fold).join("\r\n")}\r\n`;
}
