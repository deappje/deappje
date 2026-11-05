// @vitest-environment jsdom
import { cleanup, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { CalendarEntry, TimelineEntry } from "./core";
import { body, type Fields } from "./core/objects";
import { addMember, type Browser, fields, HOUR_MS, newGroup, ofType, post, profile, syncAll, World } from "./core/testing";
import { monthOf } from "./screens/group/dates";
import { PAGE } from "./screens/group/Timeline";
import { downloads, focus, go, indicator, leave, open, PNG } from "./screens/testing";

// Feature suite, "Derivations" on the screens (F70-F79 of
// docs/01-deappje/03-testing.md): what a screen shows that no object
// holds is one call of the core. Each scenario draws the screen over a
// real client on the wasm ModelServer and holds it against what that
// call answers, never against a number worked out here.

let world: World;
beforeAll(async () => {
  world = await World.open(70);
});
afterAll(() => world?.free());
afterEach(leave);

/** Anna (A) and Bob (B) in a group, each with a profile, everything synced. */
async function pair(name: string) {
  const { A, B } = world.users();
  const a = await world.browser(A);
  const b = await world.browser(B);
  const g = await newGroup(a, name);
  await addMember(a, b, g);
  await a.core.createObject(g, undefined, body("MemberProfile", { display_name: "Anna", avatar: [] }));
  await b.core.createObject(g, undefined, body("MemberProfile", { display_name: "Bob", avatar: [] }));
  await syncAll(a, b, a);
  return { a, b, g, A, B, done: () => [a, b].forEach((x) => x.dispose()) };
}

/** The screen's own sync is done and nothing waits to be sent. */
async function settled() {
  await waitFor(() => expect(indicator().textContent).toBe(""));
  await waitFor(() => expect(document.querySelector(".pending")).toBeNull());
}

describe("derivations on the screens", () => {
  it("F70 timeline: posts between the folded activity, newest first, as the core projects it; narrowed by kind, paged, a subgroup's among it", async () => {
    const { a, b, g, done } = await pair("Timeline");
    const photo = (by: Browser, parent: string, caption = "") => by.core.createObject(g, parent, body("Photo", { width: 1, height: 1, caption, thumbnail: [...PNG] }));
    const album = await b.core.createObject(g, undefined, body("Album", { title: "Summer" }));
    await syncAll(b, a);
    const beach = await post(a, g, "the beach");
    await syncAll(a, b);
    await photo(b, beach, "low tide");
    await b.core.createObject(g, beach, body("Comment", { text: "lovely" }));
    await b.core.createObject(g, beach, body("Reaction", { emoji: "❤️" }));
    // Thirteen photos into the album: twelve within the hour, one more than an hour after the first.
    for (let i = 0; i < 12; i++) await photo(b, album);
    world.clock.advance(HOUR_MS + 60_000);
    await photo(b, album);
    await syncAll(b, a);

    /** The timeline as the screen draws it: each entry's kind and what it says. */
    const drawn = () => [...within(screen.getByRole("list", { name: "Timeline" })).getAllByRole("listitem")].filter((li) => li.hasAttribute("data-kind")).map((li) => [li.getAttribute("data-kind"), li.querySelector(":scope > a, :scope > p.text")?.textContent]);
    /** The same of what the core answers. */
    const answered = (entries: TimelineEntry[]) => entries.map((e) => e.kind);
    const kinds = () => drawn().map((d) => d[0]);

    for (const [who, mine] of [[a, ""], [b, "mine"]] as const) {
      open(who, `/g/${g}`);
      await screen.findByRole("list", { name: "Timeline" });
      const entries = await who.core.timeline(g, undefined);
      expect(answered(entries)).toEqual(["photo_added", "photo_added", "post", "album_created"]);
      await waitFor(() => expect(kinds()).toEqual(answered(entries)));
      // The folded lines say what the core's entry says: who, how many, to what.
      expect(drawn().map((d) => d[1])).toEqual(["Bob added a photo to Summer", "Bob added 12 photos to Summer", "the beach", "Bob made the album Summer"]);
      expect(entries.map((e) => [e.count, e.subject_title])).toEqual([[1, "Summer"], [12, "Summer"], [1, ""], [1, ""]]);
      // Each leads to what it is about.
      const lines = within(screen.getByRole("list", { name: "Timeline" }));
      for (const line of ["Bob added a photo to Summer", "Bob added 12 photos to Summer", "Bob made the album Summer"]) expect(lines.getByRole("link", { name: line }).getAttribute("href")).toBe(`/g/${g}/photos/${album}`);
      // The post carries what the entry names: its photo, its comment, its reactions, `mine` for who reacted.
      const entry = entries[2];
      const item = within(screen.getByText("the beach").closest("li") as HTMLElement);
      expect(item.getAllByRole("img").map((i) => i.getAttribute("alt"))).toEqual(["low tide"]);
      expect(entry.photo_ids).toHaveLength(1);
      expect(within(item.getByRole("list", { name: "Comments" })).getAllByRole("listitem").map((li) => li.querySelector("p.text")!.textContent)).toEqual(["lovely"]);
      expect(entry.comment_ids).toHaveLength(1);
      expect(within(item.getByRole("list", { name: "Reactions" })).getAllByRole("listitem").map((li) => [li.textContent, li.className])).toEqual(entry.reactions.map((r) => [`${r.emoji} ${r.count}`, r.mine ? "mine" : ""]));
      expect(entry.reactions).toEqual([{ emoji: "❤️", count: 1, mine: mine === "mine" }]);
      cleanup();
    }

    // Narrowed to a kind: the core keeps only those, and the choice is this browser's to keep.
    open(a, `/g/${g}`);
    await screen.findByRole("list", { name: "Timeline" });
    fireEvent.change(screen.getByLabelText("Show"), { target: { value: "photos" } });
    await waitFor(async () => expect(kinds()).toEqual(answered(await a.core.timeline(g, ["photo_added", "album_created"]))));
    expect(kinds()).toEqual(["photo_added", "photo_added", "album_created"]);
    fireEvent.change(screen.getByLabelText("Show"), { target: { value: "chat" } });
    await screen.findByText("Nothing of this kind yet.");
    fireEvent.change(screen.getByLabelText("Show"), { target: { value: "posts" } });
    await waitFor(() => expect(kinds()).toEqual(["post"]));
    cleanup();
    open(a, `/g/${g}`);
    await waitFor(() => expect(kinds()).toEqual(["post"]));
    expect(screen.getByLabelText("Show")).toHaveProperty("value", "posts");
    fireEvent.change(screen.getByLabelText("Show"), { target: { value: "" } });
    await waitFor(() => expect(kinds()).toHaveLength(4));

    // A line followed leads to the album.
    fireEvent.click(screen.getByRole("link", { name: "Bob added 12 photos to Summer" }));
    expect(window.location.pathname).toBe(`/g/${g}/photos/${album}`);
    expect(screen.getAllByRole("img")).toHaveLength(13);
    fireEvent.click(within(screen.getByRole("navigation", { name: "Sections" })).getByRole("link", { name: /^Timeline/ }));
    await screen.findByRole("list", { name: "Timeline" });

    // A page at a time: the core is asked for as many as are shown, and for more when asked.
    for (let i = 1; i <= PAGE + 5; i++) await post(a, g, `post ${i}`);
    await a.core.sync();
    focus();
    await waitFor(() => expect(drawn()[0][1]).toBe(`post ${PAGE + 5}`));
    expect(kinds()).toEqual(answered(await a.core.timeline(g, undefined, 0, PAGE)));
    expect(kinds()).toHaveLength(PAGE);
    fireEvent.click(screen.getByRole("button", { name: "Show older" }));
    await waitFor(async () => expect(kinds()).toEqual(answered(await a.core.timeline(g, undefined))));
    expect(kinds()).toHaveLength(PAGE + 5 + 4);
    expect(screen.queryByRole("button", { name: "Show older" })).toBeNull();
    expect(drawn().at(-1)).toEqual(["album_created", "Bob made the album Summer"]);

    // What happens in a subgroup stands in its parent's timeline for who holds both, named as the subgroup's.
    const sub = await a.core.createGroup(g);
    await a.core.createObject(sub, undefined, profile("Surprise"));
    const secret = await a.core.createObject(sub, undefined, body("Post", { text: "a secret for Bob's birthday" }));
    await a.core.createObject(sub, undefined, body("TodoList", { title: "Presents" }));
    await a.core.sync();
    focus();
    const found = await screen.findByText("a secret for Bob's birthday");
    const theirs = (await a.core.timeline(g, undefined)).filter((e) => e.group_id === sub);
    expect(theirs.map((e) => [e.kind, e.object_ids[0]])).toContainEqual(["post", secret]);
    expect(within(found.closest("li") as HTMLElement).getByRole("link", { name: "Surprise" }).getAttribute("href")).toBe(`/g/${sub}`);
    const list = screen.getByRole("link", { name: "Anna made the list Presents" });
    expect(list.getAttribute("href")).toMatch(new RegExp(`^/g/${sub}/lists/`));
    expect(within(list.closest("li") as HTMLElement).getByRole("link", { name: "Surprise" })).toBeDefined();
    cleanup();
    // Bob, who is not in it, has none of it.
    await b.core.sync();
    open(b, `/g/${g}`);
    await waitFor(() => expect(drawn()[0][1]).toBe(`post ${PAGE + 5}`));
    expect((await b.core.timeline(g, undefined)).some((e) => e.group_id === sub)).toBe(false);
    expect(screen.queryByText("a secret for Bob's birthday")).toBeNull();
    expect(screen.queryByRole("link", { name: "Surprise" })).toBeNull();

    // A deleted album leaves no entry.
    await a.core.deleteObject(g, album);
    await a.core.sync();
    await b.core.sync();
    focus();
    fireEvent.change(screen.getByLabelText("Show"), { target: { value: "photos" } });
    await screen.findByText("Nothing of this kind yet.");
    expect(await b.core.timeline(g, ["photo_added", "album_created"])).toEqual([]);
    await settled();
    done();
  });

  it("F71 calendar: a month as the core derives it, events with a yearly one's occurrence and the members' birthdays by date; the .ics holds the same entries (F89)", async () => {
    const { a, b, g, A, B, done } = await pair("Calendar");
    const at = (local: string) => new Date(local).getTime();
    const day = (y: number, m: number, d: number) => Date.UTC(y, m - 1, d);
    const event = (by: Browser, f: Partial<Fields["Event"]> & { title: string; starts: number; ends: number }) => by.core.createObject(g, undefined, body("Event", { all_day: false, location: "", yearly: false, ...f }));
    // A timed event, an all-day one over four days, a yearly all-day one from 1950, and two birthdays: one with a year, one on 29 February without.
    const dinner = await event(a, { title: "Dinner", starts: at("2026-11-14T18:00"), ends: at("2026-11-14T20:00"), location: "The Pub, upstairs" });
    const trip = await event(a, { title: "Trip", starts: day(2026, 11, 10), ends: day(2026, 11, 14), all_day: true });
    const founded = await event(a, { title: "Founding day", starts: day(1950, 11, 20), ends: day(1950, 11, 21), all_day: true, yearly: true });
    await a.core.createObject(g, undefined, body("MemberProfile", { display_name: "Anna", avatar: [], birthday: { month: 11, day: 5, year: 1990 } }));
    await b.core.createObject(g, undefined, body("MemberProfile", { display_name: "Bob", avatar: [], birthday: { month: 2, day: 29 } }));
    await syncAll(a, b, a);
    const annas = a.core.memberProfileId(g, A);
    const bobs = a.core.memberProfileId(g, B);

    /** The calendar as the screen draws it: each date with the keys of the entries under it. */
    const drawn = () => [...document.querySelectorAll("section.day")].map((d) => [d.querySelector("time")!.getAttribute("datetime"), ...[...d.querySelectorAll("li[data-key]")].map((li) => li.getAttribute("data-key"))]);
    /** What the core answers for the month in the path. */
    const answered = (by: Browser, month: string) => {
      const m = monthOf(month);
      return by.core.calendar(g, m.firstDay, m.lastDay, m.fromMs, m.toMs);
    };
    const row = (key: string) => within(document.querySelector(`li[data-key="${key}"]`) as HTMLElement);

    for (const who of [a, b]) {
      open(who, `/g/${g}/calendar/2026-11`);
      await waitFor(() => expect(drawn()).toHaveLength(4));
      const november = await answered(who, "2026-11");
      // The same on both, by start: the birthday, the four days, the timed event, the yearly occurrence.
      expect(november.map((e: CalendarEntry) => [e.key, e.kind, e.first_day, e.last_day, e.years])).toEqual([
        [`${annas}@2026`, "birthday", "2026-11-05", "2026-11-05", 36],
        [trip, "event", "2026-11-10", "2026-11-13", undefined],
        [dinner, "event", november[2].first_day, november[2].last_day, undefined],
        [`${founded}@2026`, "event", "2026-11-20", "2026-11-20", 76],
      ]);
      // The screen draws those entries and no others, each under its date.
      expect(drawn()).toEqual([
        ["2026-11-05", `${annas}@2026`],
        ["2026-11-10", trip],
        ["2026-11-14", dinner],
        ["2026-11-20", `${founded}@2026`],
      ]);
      expect(within(screen.getByRole("navigation", { name: "Month" })).getByRole("heading", { level: 3 }).textContent).toMatch(/2026/);
      // What each says is the entry's: whose birthday and the age it brings, the days, the instants, the years since the first.
      expect(row(`${annas}@2026`).getByText("Anna's birthday")).toBeDefined();
      expect(row(`${annas}@2026`).getByText(`All day · turns ${november[0].years}`)).toBeDefined();
      expect(row(trip).getByText(/^All day, until .*13/)).toBeDefined();
      expect(row(dinner).getByText(/ · The Pub, upstairs$/)).toBeDefined();
      expect(row(`${founded}@2026`).getByText(`All day · every year · ${november[3].years} years on`)).toBeDefined();
      // A birthday is its member's profile: nothing to edit or delete here. An event has both.
      expect(row(`${annas}@2026`).queryByRole("button")).toBeNull();
      expect(row(dinner).getAllByRole("button").map((x) => x.getAttribute("aria-label"))).toEqual(["Edit Dinner", "Delete Dinner"]);
      cleanup();
    }

    // The 29 February falls on the 28th in a year without one, and on the 29th in a leap year.
    open(a, `/g/${g}/calendar/2027-02`);
    await waitFor(() => expect(drawn()).toEqual([["2027-02-28", `${bobs}@2027`]]));
    expect(row(`${bobs}@2027`).getByText("Bob's birthday")).toBeDefined();
    // No birth year, no age.
    expect(row(`${bobs}@2027`).getByText("All day")).toBeDefined();
    go(`/g/${g}/calendar/2028-02`);
    await waitFor(() => expect(drawn()).toEqual([["2028-02-29", `${bobs}@2028`]]));
    expect((await answered(a, "2028-02")).map((e) => e.first_day)).toEqual(["2028-02-29"]);
    // A month with nothing in it says so.
    go(`/g/${g}/calendar/2026-08`);
    await screen.findByText("Nothing planned this month.");
    expect(await answered(a, "2026-08")).toEqual([]);

    // "Export .ics" hands over the entries shown, the entry's key the UID, an all-day one ending on the day after its last.
    go(`/g/${g}/calendar/2026-11`);
    await waitFor(() => expect(drawn()).toHaveLength(4));
    fireEvent.click(screen.getByRole("button", { name: "Export .ics" }));
    await waitFor(() => expect(downloads).toHaveLength(1));
    expect(downloads[0]).toMatchObject({ name: "Calendar 2026-11.ics", type: "text/calendar" });
    const file = downloads[0].content as string;
    const november = await answered(a, "2026-11");
    const events = file.split("BEGIN:VEVENT").slice(1);
    expect(events.map((e) => /\r\nUID:(.*)\r\n/.exec(e)![1])).toEqual(november.map((e) => e.key));
    expect(events.map((e) => /\r\nSUMMARY:(.*)\r\n/.exec(e)![1])).toEqual(["Anna's birthday", "Trip", "Dinner", "Founding day"]);
    expect(events[1]).toContain("DTSTART;VALUE=DATE:20261110\r\nDTEND;VALUE=DATE:20261114\r\n");
    const stamp = (ms: number) => `${new Date(ms).toISOString().slice(0, 19).replace(/[-:]/g, "")}Z`;
    expect(events[2]).toContain(`DTSTART:${stamp(november[2].starts_ms)}\r\nDTEND:${stamp(november[2].ends_ms)}\r\n`);
    expect(events[2]).toContain("LOCATION:The Pub\\, upstairs\r\n");
    expect(file.startsWith("BEGIN:VCALENDAR\r\n")).toBe(true);
    expect(file.endsWith("END:VCALENDAR\r\n")).toBe(true);
    // A year from here: what the core answers for the twelve months, the birthdays of next year among them.
    fireEvent.click(screen.getByRole("button", { name: "Export a year from here as .ics" }));
    await waitFor(() => expect(downloads).toHaveLength(2));
    expect(downloads[1].name).toBe("Calendar 2026-11 to 2027-10.ics");
    const year = await a.core.calendar(g, "2026-11-01", "2027-10-31", monthOf("2026-11").fromMs, monthOf("2027-10").toMs);
    expect((downloads[1].content as string).split("BEGIN:VEVENT").slice(1).map((e) => /\r\nUID:(.*)\r\n/.exec(e)![1])).toEqual(year.map((e) => e.key));
    expect(year.map((e) => e.key)).toContain(`${bobs}@2027`);

    // An edit on the other device moves the entry here, a delete takes it away.
    const moved = fields<Fields["Event"]>(await b.core.readObject(g, dinner));
    await b.core.editObject(g, dinner, body("Event", { ...moved, starts: at("2026-11-21T18:00"), ends: at("2026-11-21T20:00") }));
    await b.core.deleteObject(g, trip);
    await b.core.sync();
    focus();
    await waitFor(() =>
      expect(drawn()).toEqual([
        ["2026-11-05", `${annas}@2026`],
        ["2026-11-20", `${founded}@2026`],
        ["2026-11-21", dinner],
      ]),
    );
    expect((await answered(a, "2026-11")).map((e) => e.key)).toEqual([`${annas}@2026`, `${founded}@2026`, dinner]);

    // An event made in the form for another month takes the calendar there; deleting one occurrence of a yearly event deletes the event.
    const form = within(screen.getByRole("form", { name: "A new event" }));
    fireEvent.change(form.getByLabelText("Title"), { target: { value: "New Year's walk" } });
    fireEvent.click(form.getByLabelText("All day"));
    fireEvent.change(form.getByLabelText("Starts"), { target: { value: "2027-01-01" } });
    fireEvent.click(form.getByRole("button", { name: "Add the event" }));
    await waitFor(() => expect(window.location.pathname).toBe(`/g/${g}/calendar/2027-01`));
    await waitFor(() => expect(drawn().map((d) => d[0])).toEqual(["2027-01-01"]));
    await settled();
    const walk = (await ofType(a, g, "Event")).find((o) => fields<Fields["Event"]>(o).title === "New Year's walk")!;
    expect(fields<Fields["Event"]>(walk)).toMatchObject({ starts: day(2027, 1, 1), ends: day(2027, 1, 2), all_day: true });
    go(`/g/${g}/calendar/2027-11`);
    await waitFor(() => expect(drawn().flat()).toContain(`${founded}@2027`));
    fireEvent.click(row(`${founded}@2027`).getByRole("button", { name: "Delete Founding day" }));
    await waitFor(() => expect(drawn().flat()).not.toContain(`${founded}@2027`));
    await settled();
    expect(await a.core.readObject(g, founded)).toBeUndefined();
    go(`/g/${g}/calendar/2026-11`);
    await waitFor(() => expect(drawn().flat()).toEqual(["2026-11-05", `${annas}@2026`, "2026-11-21", dinner]));
    done();
  });
});
