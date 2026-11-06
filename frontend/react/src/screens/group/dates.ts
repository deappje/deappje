// Days and moments as form fields hold them. A day (a due date, an
// expense's date, an all-day event) is kept as its midnight UTC, the same
// day for whoever looks; a moment is entered and shown in this browser's
// time zone.

export const DAY = 24 * 60 * 60 * 1000;

/** A date field's value, `YYYY-MM-DD`, for a day kept as its midnight UTC. */
export function dayValue(ms: number | undefined): string {
  return ms === undefined ? "" : new Date(ms).toISOString().slice(0, 10);
}

/** The midnight UTC of a date field's value; nothing for an empty field. */
export function dayOf(value: string): number | undefined {
  const ms = Date.parse(`${value}T00:00:00Z`);
  return Number.isNaN(ms) ? undefined : ms;
}

/** A `datetime-local` field's value for a moment, in this browser's time zone. */
export function minuteValue(ms: number): string {
  const d = new Date(ms);
  const two = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}T${two(d.getHours())}:${two(d.getMinutes())}`;
}

/** The moment of a `datetime-local` field's value; nothing for an empty field. */
export function minuteOf(value: string): number | undefined {
  const ms = new Date(value).getTime();
  return Number.isNaN(ms) ? undefined : ms;
}

/** Today, here, as a date field's value. */
export function today(): string {
  return minuteValue(Date.now()).slice(0, 10);
}

/** A day as a person reads it. */
export function dayTitle(value: string): string {
  return new Date(`${value}T12:00:00`).toLocaleDateString(undefined, { weekday: "long", year: "numeric", month: "long", day: "numeric" });
}

/** A month as the calendar's path names it, `YYYY-MM`, with the days and the instants it runs over here. */
export interface Month {
  month: string;
  firstDay: string;
  lastDay: string;
  /** The instant its first day begins at here, and the one its last day ends at (the next month's first). */
  fromMs: number;
  toMs: number;
  title: string;
  before: string;
  after: string;
}

/** The month `value` names, or the one today is in when it names none. */
export function monthOf(value: string | undefined): Month {
  const month = value && /^\d{4}-(0[1-9]|1[0-2])$/.test(value) ? value : today().slice(0, 7);
  const [year, number] = month.split("-").map(Number);
  const two = (n: number) => String(n).padStart(2, "0");
  const name = (y: number, m: number) => `${new Date(y, m, 1).getFullYear()}-${two(new Date(y, m, 1).getMonth() + 1)}`;
  return {
    month,
    firstDay: `${month}-01`,
    lastDay: `${month}-${two(new Date(year, number, 0).getDate())}`,
    fromMs: new Date(year, number - 1, 1).getTime(),
    toMs: new Date(year, number, 1).getTime(),
    title: new Date(year, number - 1, 1).toLocaleDateString(undefined, { month: "long", year: "numeric" }),
    before: name(year, number - 2),
    after: name(year, number),
  };
}
