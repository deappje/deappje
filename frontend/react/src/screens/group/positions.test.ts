import { describe, expect, it } from "vitest";
import type { LiveLocation } from "../../core";
import { firstEndIn, sharedUntil, takenAgo } from "./positions";

// A shared position in the members screen's words: the browser's own
// wording of what the core answered (`liveLocations`).

const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;

describe("takenAgo", () => {
  it("words a position's age by the minute, and by the hour from the first", () => {
    expect(takenAgo(0)).toBe("taken just now");
    expect(takenAgo(MINUTE - 1)).toBe("taken just now");
    expect(takenAgo(MINUTE)).toBe("taken a minute ago");
    expect(takenAgo(2 * MINUTE - 1)).toBe("taken a minute ago");
    expect(takenAgo(42 * MINUTE)).toBe("taken 42 minutes ago");
    expect(takenAgo(HOUR)).toBe("taken an hour ago");
    expect(takenAgo(9 * HOUR + 59 * MINUTE)).toBe("taken 9 hours ago");
  });
});

describe("sharedUntil", () => {
  const time = (d: Date) => d.toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
  const now = new Date(2026, 6, 14, 18, 5).getTime();

  it("says the time of day when the share ends today, and the day when it does not", () => {
    const tonight = new Date(2026, 6, 14, 23, 50);
    expect(sharedUntil(tonight.getTime(), now)).toBe(`until ${time(tonight)}`);
    const tomorrow = new Date(2026, 6, 15, 1, 30);
    expect(sharedUntil(tomorrow.getTime(), now)).toBe(`until tomorrow at ${time(tomorrow)}`);
    const later = new Date(2026, 6, 17, 9, 0);
    expect(sharedUntil(later.getTime(), now)).toBe(`until ${later.toLocaleDateString(undefined, { weekday: "long", month: "long", day: "numeric" })} at ${time(later)}`);
  });
});

describe("firstEndIn", () => {
  const at = (recorded: number, age: number, until: number): LiveLocation => ({ user_id: "u", geo: { lat: 0, lng: 0 }, accuracy_m: 10, recorded_at_ms: recorded, age_ms: age, until_ms: until, mine: false });

  it("is how long after the core answered the first of the positions ends", () => {
    expect(firstEndIn([])).toBeUndefined();
    // Answered at 1000 + 500: one ends 2000 later, the other 500 later.
    expect(firstEndIn([at(1000, 500, 3500), at(1200, 300, 2000)])).toBe(500);
    // One that ends as it is answered is asked about again at once.
    expect(firstEndIn([at(1000, 500, 1400)])).toBe(0);
  });
});
