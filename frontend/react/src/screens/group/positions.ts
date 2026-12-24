import type { LiveLocation } from "../../core";

// A shared position as the members screen words it: whose, how long ago it
// was taken and until when it is shared, as the core answered
// (`liveLocations`). Never where: the browser has no map yet, and a link
// to another maps app would hand the place to whoever runs it
// (docs/01-deappje/08-map.md). The words are the browser's own; which
// positions there are, their age and their end are the core's.

const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;

/** How long ago a position was taken, from its age as the core answered it. */
export function takenAgo(ageMs: number): string {
  if (ageMs < MINUTE) return "taken just now";
  if (ageMs < HOUR) {
    const minutes = Math.floor(ageMs / MINUTE);
    return `taken ${minutes === 1 ? "a minute" : `${minutes} minutes`} ago`;
  }
  const hours = Math.floor(ageMs / HOUR);
  return `taken ${hours === 1 ? "an hour" : `${hours} hours`} ago`;
}

/** Until when a position is shared: a time of day, on the day it ends when that is not today here. */
export function sharedUntil(untilMs: number, nowMs: number): string {
  const end = new Date(untilMs);
  const time = end.toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
  const day = (d: Date) => `${d.getFullYear()}-${d.getMonth()}-${d.getDate()}`;
  const tomorrow = new Date(nowMs);
  tomorrow.setDate(tomorrow.getDate() + 1);
  if (day(end) === day(new Date(nowMs))) return `until ${time}`;
  if (day(end) === day(tomorrow)) return `until tomorrow at ${time}`;
  return `until ${end.toLocaleDateString(undefined, { weekday: "long", month: "long", day: "numeric" })} at ${time}`;
}

/** The moment the core answered at: what a position's age was measured from. */
export function answeredAt(p: LiveLocation): number {
  return p.recorded_at_ms + p.age_ms;
}

/**
 * How long until the first of the positions ends, from when the core
 * answered: the screen asks again then, so one past its end is gone
 * between two syncs too. Nothing when none is shown.
 */
export function firstEndIn(positions: readonly LiveLocation[]): number | undefined {
  if (positions.length === 0) return undefined;
  return Math.max(0, Math.min(...positions.map((p) => p.until_ms - answeredAt(p))));
}
