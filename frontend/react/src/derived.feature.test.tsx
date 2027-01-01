// @vitest-environment jsdom
import { cleanup, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { type CalendarEntry, type PollTally, type PoolBalances, splitExpense, type TimelineEntry } from "./core";
import { body, type Fields } from "./core/objects";
import { addMember, type Browser, failure, fields, HOUR_MS, newGroup, ofType, post, profile, syncAll, World } from "./core/testing";
import { pairingRefusal } from "./screens/Approvals";
import { formatAmount } from "./screens/group/amounts";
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

/** What the syncs had to tell, as it stands above the page. */
const notices = () => [...document.querySelectorAll("section.notices li")].map((li) => li.querySelector("span")!.textContent);
const notice = (text: RegExp) => within([...document.querySelectorAll("section.notices li")].find((li) => text.test(li.textContent ?? "")) as HTMLElement);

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

  it("F72 balances: each one's share of an expense, a pool's balances per currency and settle up, as the core derives them; a settled pool is archived", async () => {
    const { a, b, g, A, B, done } = await pair("Money");
    const general = a.core.generalPoolId(g);
    await a.core.createObjectWithId(g, general, undefined, body("ExpensePool", { title: "General", archived: false }));
    const ski = await a.core.createObject(g, undefined, body("ExpensePool", { title: "Ski trip", archived: false }));
    const expense = (pool: string, f: Partial<Fields["Expense"]> & { amount: number; description: string }) => a.core.createObject(g, pool, body("Expense", { currency: "EUR", paid_by: A, participants: [{ user_id: A, share: 0 }, { user_id: B, share: 0 }], split: "Equal", kind: "Expense", date: Date.UTC(2026, 10, 1), ...f }));
    // An equal split of an odd amount, one by weight, one in exact amounts; and one in another currency.
    const odd = await expense(ski, { amount: 10001, description: "lift passes" });
    const weighted = await expense(ski, { amount: 1200, description: "taxi", paid_by: B, split: "Weights", participants: [{ user_id: A, share: 1 }, { user_id: B, share: 2 }] });
    const exact = await expense(ski, { amount: 3000, description: "lunch", split: "Exact", participants: [{ user_id: A, share: 1000 }, { user_id: B, share: 2000 }] });
    await expense(ski, { amount: 5000, currency: "CHF", description: "fondue", paid_by: B });
    await expense(general, { amount: 600, description: "coffee" });
    await syncAll(a, b);

    const euro = (minor: number, currency = "EUR") => formatAmount(minor, currency);
    /** What the screen says of a pool's balances, per currency: what the core's answer says, in the screen's words. */
    const said = (pool: PoolBalances) =>
      pool.currencies.map((c) => ({
        currency: c.currency,
        total: `${euro(c.total, c.currency)} spent in all`,
        balances: c.balances.map((x) => `${x.user_id === A ? "Anna" : "Bob"} ${x.net > 0 ? `is owed ${euro(x.net, c.currency)}` : x.net < 0 ? `owes ${euro(-x.net, c.currency)}` : "is even"}`),
        settle: c.settle_up.map((t) => `${t.from === A ? "Anna" : "Bob"} pays ${t.to === A ? "Anna" : "Bob"} ${euro(t.amount, c.currency)}`),
      }));
    /** The same, read off the screen. */
    const drawn = () => {
      const region = within(screen.getByRole("region", { name: "Balances" }));
      return region.getAllByRole("list", { name: /^Balances in / }).map((list) => {
        const currency = list.getAttribute("aria-label")!.slice("Balances in ".length);
        const settle = region.queryByRole("list", { name: `Settle up in ${currency}` });
        return {
          currency,
          total: list.previousElementSibling!.textContent,
          balances: within(list).getAllByRole("listitem").map((li) => li.querySelector("p.balance")!.textContent),
          settle: settle ? within(settle).getAllByRole("listitem").map((li) => li.querySelector("span")!.textContent) : [],
        };
      });
    };

    for (const who of [a, b]) {
      // The pools as the core orders them, the general pool first, each with what was spent in it.
      open(who, `/g/${g}/money`);
      const pools = await who.core.poolBalances(g);
      expect(pools.map((p) => [p.title, p.general, p.settled])).toEqual([["General", true, false], ["Ski trip", false, false]]);
      await waitFor(() => expect(within(document.querySelector("section.section") as HTMLElement).getAllByRole("listitem").map((li) => [li.querySelector("a")!.textContent, li.querySelector(".meta")!.textContent])).toEqual(pools.map((p) => [p.title, `${p.currencies.map((c) => euro(c.total, c.currency)).join(" + ")} · open`])));

      // A pool's balances: per currency the total, where each one stands, and the payments that would settle it.
      go(`/g/${g}/money/${ski}`);
      const standing = (await who.core.balances(g, ski))!;
      expect(standing.currencies.map((c) => c.currency).sort()).toEqual(["CHF", "EUR"]);
      await waitFor(() => expect(drawn()).toEqual(said(standing)));
      expect(standing).toEqual(pools[1]);
      // Each expense with what each one bears of it: the odd cent, the weights, the exact amounts.
      for (const id of [odd, weighted, exact]) {
        const shares = await who.core.expenseShares(g, id);
        const description = fields<Fields["Expense"]>(await who.core.readObject(g, id)).description;
        const row = within(screen.getByText(description, { selector: "strong" }).closest("li") as HTMLElement);
        expect(row.getByText(/^Each one's share: /).textContent).toBe(`Each one's share: ${shares.map((x) => `${x.user_id === A ? "Anna" : "Bob"} ${euro(x.amount)}`).join(" · ")}`);
      }
      expect((await who.core.expenseShares(g, odd)).map((x) => x.amount).sort()).toEqual([5000, 5001]);
      cleanup();
    }

    // The form shows the core's split before anything is written, and none while it is no expense yet.
    open(a, `/g/${g}/money/${ski}`);
    await screen.findByRole("region", { name: "Balances" });
    const form = within(screen.getByRole("form", { name: "A new expense" }));
    const preview = () => form.getByRole("status", { name: "Each one's share" }).textContent;
    expect(preview()).toBe("");
    fireEvent.change(form.getByLabelText("Amount"), { target: { value: "100.01" } });
    const split = (f: Partial<Fields["Expense"]>) => splitExpense({ amount: 10001, currency: "EUR", paid_by: A, participants: [{ user_id: A, share: 0 }, { user_id: B, share: 0 }], split: "Equal", kind: "Expense", description: "", date: 0, ...f });
    const shown = (shares: { user_id: string; amount: number }[]) => `Each one's share: ${shares.map((x) => `${x.user_id === A ? "Anna" : "Bob"} ${euro(x.amount)}`).join(" · ")}`;
    expect(preview()).toBe(shown(split({})));
    fireEvent.change(form.getByLabelText("Split"), { target: { value: "Weights" } });
    fireEvent.change(form.getByLabelText("Weight of Bob"), { target: { value: "3" } });
    expect(preview()).toBe(shown(split({ split: "Weights", participants: [{ user_id: A, share: 1 }, { user_id: B, share: 3 }] })));
    fireEvent.change(form.getByLabelText("Split"), { target: { value: "Exact" } });
    fireEvent.change(form.getByLabelText("Share of Anna"), { target: { value: "1" } });
    // Exact amounts that do not add up are no expense: the core answers no shares.
    expect(preview()).toBe("");
    expect(split({ split: "Exact", participants: [{ user_id: A, share: 100 }, { user_id: B, share: 300 }] })).toEqual([]);
    fireEvent.change(form.getByLabelText("Share of Bob"), { target: { value: "99.01" } });
    expect(preview()).toBe(shown(split({ split: "Exact", participants: [{ user_id: A, share: 100 }, { user_id: B, share: 9901 }] })));
    for (const name of ["Anna", "Bob"]) fireEvent.click(within(form.getByRole("group", { name: "Who takes part" })).getByRole("checkbox", { name }));
    expect(preview()).toBe("");
    expect(await ofType(a, g, "Expense")).toHaveLength(5);

    // Settle up: the payments the core names are written down as settlements, and the pool is settled.
    const before = (await a.core.balances(g, ski))!;
    const owed = before.currencies.flatMap((c) => c.settle_up.map((t) => ({ ...t, currency: c.currency })));
    expect(owed.length).toBeGreaterThan(0);
    const region = () => within(screen.getByRole("region", { name: "Balances" }));
    expect(region().queryByRole("button", { name: "Archive the pool" })).toBeNull();
    for (const t of owed) {
      const what = `${t.from === A ? "Anna" : "Bob"} pays ${t.to === A ? "Anna" : "Bob"} ${euro(t.amount, t.currency)}`;
      await waitFor(() => expect(region().getByRole("button", { name: `Write down that ${what}` })).toHaveProperty("disabled", false));
      fireEvent.click(region().getByRole("button", { name: `Write down that ${what}` }));
      await waitFor(() => expect(region().queryByRole("button", { name: `Write down that ${what}` })).toBeNull());
      await settled();
    }
    expect((await ofType(a, g, "Settlement")).map((o) => fields<Fields["Settlement"]>(o)).map((f) => ({ from: f.from, to: f.to, amount: f.amount, currency: f.currency })).sort((x, y) => x.currency.localeCompare(y.currency))).toEqual(owed.sort((x, y) => x.currency.localeCompare(y.currency)));
    const after = (await a.core.balances(g, ski))!;
    expect([after.settled, after.archivable]).toEqual([true, true]);
    await waitFor(() => expect(drawn()).toEqual(said(after)));
    expect(drawn().every((c) => c.settle.length === 0 && c.balances.every((x) => x.endsWith("is even")))).toBe(true);
    expect(region().getByText("Everyone is even in this pool.")).toBeDefined();
    // On the other device the pool is settled too.
    await b.core.sync();
    expect([(await b.core.balances(g, ski))!.settled, (await b.core.balances(g, ski))!.archivable]).toEqual([true, true]);

    // A pool the core calls archivable is archived from here; archived, it sorts after the pools in use.
    await a.core.createObject(g, undefined, body("ExpensePool", { title: "Dinners", archived: false }));
    fireEvent.click(region().getByRole("button", { name: "Archive the pool" }));
    await waitFor(() => expect(screen.getByRole("heading", { level: 3, name: /Ski trip/ }).textContent).toBe("Ski trip (archived)"));
    await settled();
    expect(region().queryByRole("button", { name: "Archive the pool" })).toBeNull();
    go(`/g/${g}/money`);
    const listed = () => within(document.querySelector("section.section") as HTMLElement).getAllByRole("listitem").map((li) => li.querySelector("a")!.textContent);
    await waitFor(async () => expect(listed()).toEqual((await a.core.poolBalances(g)).map((p) => p.title)));
    expect(listed()).toEqual(["General", "Dinners", "Ski trip"]);
    expect(within(screen.getByRole("link", { name: "Ski trip" }).closest("li") as HTMLElement).getByText(/settled · archived$/)).toBeDefined();

    // The general pool is never archived, settled or not; a new expense in an archived pool unsettles it.
    go(`/g/${g}/money/${general}`);
    const coffee = (await a.core.balances(g, general))!;
    await waitFor(() => expect(drawn()).toEqual(said(coffee)));
    for (const t of coffee.currencies[0].settle_up) fireEvent.click(region().getByRole("button", { name: `Write down that ${t.from === A ? "Anna" : "Bob"} pays ${t.to === A ? "Anna" : "Bob"} ${euro(t.amount)}` }));
    await waitFor(() => expect(region().getByText("Everyone is even in this pool.")).toBeDefined());
    await settled();
    expect([(await a.core.balances(g, general))!.settled, (await a.core.balances(g, general))!.archivable]).toEqual([true, false]);
    expect(region().queryByRole("button", { name: "Archive the pool" })).toBeNull();
    await b.core.sync();
    await b.core.createObject(g, ski, body("Expense", { amount: 800, currency: "EUR", paid_by: B, participants: [{ user_id: A, share: 0 }, { user_id: B, share: 0 }], split: "Equal", kind: "Expense", description: "one more", date: Date.UTC(2026, 10, 9) }));
    await b.core.sync();
    go(`/g/${g}/money/${ski}`);
    focus();
    await screen.findByText("one more", { selector: "strong" });
    const again = (await a.core.balances(g, ski))!;
    expect([again.settled, again.archived]).toEqual([false, true]);
    await waitFor(() => expect(drawn()).toEqual(said(again)));
    expect(region().queryByText("Everyone is even in this pool.")).toBeNull();
    done();
  });

  it("F73 poll tallies: each option with who said yes and maybe, one's own answer, the options in the lead, as the core tallies them", async () => {
    const { a, b, g, A, B, done } = await pair("Polls");
    const [pub, club, home] = [crypto.randomUUID(), crypto.randomUUID(), crypto.randomUUID()];
    // Options out of `pos` order in the value: the tally orders them.
    const where = await a.core.createObject(g, undefined, body("Poll", { question: "Where?", kind: "Choice", options: [{ id: home, text: "Home", pos: 3 }, { id: pub, text: "Pub", pos: 1 }, { id: club, text: "Club", pos: 2 }], multi: false }));
    const [d1, d2] = [crypto.randomUUID(), crypto.randomUUID()];
    const closes = world.clock.nowMs() + 2 * HOUR_MS;
    const when = await a.core.createObject(g, undefined, body("Poll", { question: "When?", kind: "Dates", options: [{ id: d1, text: "", slot: Date.UTC(2026, 11, 30, 19), pos: 1 }, { id: d2, text: "", slot: Date.UTC(2026, 11, 31, 19), pos: 2 }], multi: true, closes_at: closes }));
    await syncAll(a, b);

    const name = (id: string) => (id === A ? "Anna" : "Bob");
    /** How the screen says the core's tally of one option. */
    const said = (t: PollTally) =>
      t.options.map((o) => {
        const named = (n: number, word: string, who: string[]) => `${n} ${word}${who.length > 0 ? ` (${who.map(name).join(", ")})` : ""}`;
        const parts = [named(o.yes, "yes", o.yes_voters)];
        if (t.kind === "Dates" || o.maybe > 0) parts.push(named(o.maybe, "maybe", o.maybe_voters));
        if (t.kind === "Dates") parts.push(`${o.no} no`);
        return [o.option_id, `${parts.join(" · ")}${t.leading.includes(o.option_id) ? " · leading" : ""}`];
      });
    /** The same, read off the screen: every option in the order drawn, with what stands beside it. */
    const drawn = (question: string) => [...screen.getByRole("article", { name: question }).querySelectorAll("[data-option]")].map((o) => [o.getAttribute("data-option"), o.querySelector(".tally")!.textContent]);
    const poll = (question: string) => within(screen.getByRole("article", { name: question }));
    const agrees = async (by: Browser, id: string, question: string) => {
      const tally = (await by.core.pollTally(g, id))!;
      await waitFor(() => expect(drawn(question)).toEqual(said(tally)));
      expect(poll(question).getByText(tally.voters === 0 ? "Nobody has answered yet." : `${tally.voters} answered`)).toBeDefined();
      return tally;
    };

    open(a, `/g/${g}/polls`);
    await screen.findByRole("article", { name: "Where?" });
    // Before a vote: every option at nothing, in `pos` order, none in the lead.
    const empty = await agrees(a, where, "Where?");
    expect(empty.options.map((o) => o.text)).toEqual(["Pub", "Club", "Home"]);
    expect([empty.voters, empty.voted, empty.leading]).toEqual([0, false, []]);
    expect(drawn("Where?").map((d) => d[1])).toEqual(["0 yes", "0 yes", "0 yes"]);

    // Anna answers on the screen, Bob on his device: both get the same counts, each their own answer.
    fireEvent.click(poll("Where?").getByRole("radio", { name: "Pub" }));
    await waitFor(() => expect(poll("Where?").getByRole("status").textContent).toBe("Your answer: Pub"));
    await settled();
    await b.core.sync();
    await b.core.createObject(g, where, body("Vote", { answers: [{ option_id: club, answer: "Yes" }] }));
    await b.core.sync();
    focus();
    await waitFor(() => expect(poll("Where?").getByText("2 answered")).toBeDefined());
    const tied = await agrees(a, where, "Where?");
    // A tie names both in the lead; `mine` is one's own.
    expect(tied.leading.sort()).toEqual([pub, club].sort());
    expect(drawn("Where?").map((d) => d[1])).toEqual(["1 yes (Anna) · leading", "1 yes (Bob) · leading", "0 yes"]);
    expect(tied.options.map((o) => o.mine)).toEqual(["Yes", "No", "No"]);
    expect(poll("Where?").getAllByRole("radio").map((r) => (r as HTMLInputElement).checked)).toEqual([true, false, false]);
    const bobs = (await b.core.pollTally(g, where))!;
    expect(bobs.options.map((o) => [o.yes, o.maybe, o.no])).toEqual(tied.options.map((o) => [o.yes, o.maybe, o.no]));
    expect(bobs.options.map((o) => o.mine)).toEqual(["No", "Yes", "No"]);
    for (const o of tied.options) expect(o.yes + o.maybe + o.no).toBe(tied.voters);

    // Voting again changes the tally and not the number who answered.
    fireEvent.click(poll("Where?").getByRole("radio", { name: "Club" }));
    await waitFor(() => expect(drawn("Where?").map((d) => d[1])).toEqual(["0 yes", "2 yes (Anna, Bob) · leading", "0 yes"]));
    await settled();
    const moved = await agrees(a, where, "Where?");
    expect([moved.voters, moved.leading]).toEqual([2, [club]]);

    // The dates poll leads by yes, then by maybe.
    const slots = () => poll("When?").getAllByRole("group").map((slot) => within(slot));
    fireEvent.click(slots()[0].getByRole("radio", { name: "Yes" }));
    await waitFor(() => expect(slots()[0].getByRole("radio", { name: "Yes" })).toHaveProperty("checked", true));
    await settled();
    fireEvent.click(slots()[1].getByRole("radio", { name: "Yes" }));
    await waitFor(() => expect(slots()[1].getByRole("radio", { name: "Yes" })).toHaveProperty("checked", true));
    await settled();
    await b.core.sync();
    await b.core.createObject(g, when, body("Vote", { answers: [{ option_id: d1, answer: "No" }, { option_id: d2, answer: "Maybe" }] }));
    await b.core.sync();
    focus();
    await waitFor(() => expect(poll("When?").getByText("2 answered")).toBeDefined());
    const dates = await agrees(a, when, "When?");
    expect(dates.leading).toEqual([d2]);
    expect(drawn("When?").map((d) => d[1])).toEqual(["1 yes (Anna) · 0 maybe · 1 no", "1 yes (Anna) · 1 maybe (Bob) · 0 no · leading"]);
    expect(dates.closed).toBe(false);

    // On Bob's screen the same tally, with his own answers marked.
    cleanup();
    open(b, `/g/${g}/polls`);
    await screen.findByRole("article", { name: "When?" });
    await agrees(b, when, "When?");
    await agrees(b, where, "Where?");
    expect(slots().map((slot) => slot.getAllByRole("radio").map((r) => (r as HTMLInputElement).checked))).toEqual([[false, false, true], [false, true, false]]);
    expect(poll("Where?").getByRole("status").textContent).toBe("Your answer: Club");

    // Past `closes_at` by the device's clock the poll is closed: the tally stands, and the screen takes no more answers.
    world.clock.advance(3 * HOUR_MS);
    focus();
    await waitFor(() => expect(poll("When?").getByText(/ · closed /)).toBeDefined());
    expect((await b.core.pollTally(g, when))!.closed).toBe(true);
    expect(slots().every((slot) => (slot.getAllByRole("radio")[0].closest("fieldset") as HTMLFieldSetElement).disabled)).toBe(true);
    expect(poll("When?").queryByRole("button", { name: "Take my answer back" })).toBeNull();
    await agrees(b, when, "When?");
    // A poll without a closing time stays open.
    expect((poll("Where?").getAllByRole("radio")[0].closest("fieldset") as HTMLFieldSetElement).disabled).toBe(false);
    done();
  });

  it("F74 unread: the groups list and a group's sections show what the core counts; a section that is shown is seen", async () => {
    const { a, b, g, done } = await pair("Unread");
    const list = await b.core.createObject(g, undefined, body("TodoList", { title: "Shopping" }));
    const item = await b.core.createObject(g, list, body("TodoItem", { text: "milk", done: false, pos: 1 }));
    await syncAll(b, a);
    // Anna has looked at all of it: the whole group is seen on her device.
    await a.core.markSeen(g, undefined);

    /** What stands beside the group in the list, and beside each of its sections: the number drawn, none for nothing. */
    const beside = (row: Element | null) => Number(row?.querySelector(".badge")?.firstChild?.textContent ?? 0);
    const inList = () => beside(screen.getByRole("link", { name: "Unread" }).closest("li"));
    const inSections = () => Object.fromEntries([...screen.getByRole("navigation", { name: "Sections" }).querySelectorAll("a")].map((l) => [l.firstChild!.textContent, beside(l)]).filter(([, n]) => n !== 0));
    /** The same of what the core answers. */
    const counted = async (by: Browser) => Object.fromEntries((await by.core.unread(g)).sections.filter((x) => x.count > 0).map((x) => [({ timeline: "Timeline", chat: "Chat", photos: "Photos", lists: "Lists", notes: "Notes", calendar: "Calendar", polls: "Polls", money: "Money", places: "Map" })[x.section], x.count]));
    const total = async (by: Browser) => (await by.core.unreadCounts()).find((u) => u.group_id === g)?.total ?? 0;

    // After joining: nothing, history is not news.
    open(b, "/");
    await screen.findByRole("link", { name: "Unread" });
    expect([await total(b), inList()]).toEqual([0, 0]);

    // Anna posts and sends two messages: nothing on her own device, three beside the group on Bob's.
    const beach = await post(a, g, "the beach");
    await a.core.createObject(g, undefined, body("Message", { text: "one" }));
    await a.core.createObject(g, undefined, body("Message", { text: "two" }));
    await a.core.sync();
    expect(await total(a)).toBe(0);
    focus();
    await waitFor(() => expect(inList()).toBe(3));
    expect(await total(b)).toBe(3);
    expect(screen.getByRole("link", { name: "Unread" }).closest("li")!.querySelector(".badge")!.textContent).toBe("3 unread");
    expect(await counted(b)).toEqual({ Timeline: 1, Chat: 2 });

    // The group opens on its timeline, which is thereby seen; the chat's two stand beside it.
    fireEvent.click(screen.getByRole("link", { name: "Unread" }));
    await screen.findByText("the beach");
    await waitFor(() => expect(inSections()).toEqual({ Chat: 2 }));
    expect(await counted(b)).toEqual({ Chat: 2 });
    // The chat shown is the chat seen.
    fireEvent.click(within(screen.getByRole("navigation", { name: "Sections" })).getByRole("link", { name: /^Chat/ }));
    await screen.findByText("two");
    await waitFor(() => expect(inSections()).toEqual({}));
    expect(await total(b)).toBe(0);

    // What arrives in the section that is open is seen as it is shown; what arrives elsewhere is counted.
    // A comment under the post counts in the timeline, a reaction does not.
    await a.core.createObject(g, undefined, body("Message", { text: "three" }));
    await a.core.createObject(g, beach, body("Comment", { text: "it was cold" }));
    await a.core.createObject(g, beach, body("Reaction", { emoji: "🥶" }));
    await a.core.sync();
    focus();
    await screen.findByText("three");
    await waitFor(() => expect(inSections()).toEqual({ Timeline: 1 }));
    expect(await counted(b)).toEqual({ Timeline: 1 });
    // Bob's item ticked by Anna is news to Bob, in the lists, and not to Anna.
    const milk = fields<Fields["TodoItem"]>(await a.core.readObject(g, item));
    await a.core.editObject(g, item, body("TodoItem", { ...milk, done: true }));
    await a.core.sync();
    focus();
    await waitFor(() => expect(inSections()).toEqual({ Timeline: 1, Lists: 1 }));
    expect(await counted(b)).toEqual({ Timeline: 1, Lists: 1 });
    expect(await total(a)).toBe(0);

    // Back in the list the group carries what is left; seen, it carries nothing.
    fireEvent.click(screen.getByRole("link", { name: "Groups" }));
    go("/");
    await waitFor(() => expect(inList()).toBe(2));
    expect(await total(b)).toBe(2);
    go(`/g/${g}/lists`);
    await screen.findByRole("link", { name: "Shopping" });
    await waitFor(() => expect(inSections()).toEqual({ Timeline: 1 }));
    go(`/g/${g}`);
    await screen.findByText("it was cold");
    await waitFor(() => expect(inSections()).toEqual({}));
    expect(await total(b)).toBe(0);

    // The markers are the device's and hold after a restart: the same browser opened again has nothing unread,
    // and counts what comes after.
    cleanup();
    const again = await world.browser(b.userId, b);
    await again.core.sync();
    open(again, "/");
    await screen.findByRole("link", { name: "Unread" });
    expect([await total(again), inList()]).toEqual([0, 0]);
    await a.core.createObject(g, undefined, body("Message", { text: "four" }));
    await a.core.sync();
    focus();
    await waitFor(() => expect(inList()).toBe(1));
    expect((await again.core.unread(g)).sections.find((x) => x.section === "chat")?.count).toBe(1);
    again.dispose();
    done();
  });

  it("F75 message retention: the device whose sync deletes the messages a group no longer keeps tells its person", async () => {
    const { a, b, g, done } = await pair("Retention");
    const old = await a.core.createObject(g, undefined, body("Message", { text: "from long ago" }));
    await syncAll(a, b);
    await b.core.createObject(g, old, body("Message", { text: "a reply to it", reply_to: old }));
    await syncAll(b, a);
    open(b, `/g/${g}/chat`);
    await screen.findByText("from long ago", { selector: "p.text" });
    expect(notices()).toEqual([]);

    // A day short of twelve months nothing happens; a day past, the first sync takes both and says so.
    const DAY = 24 * HOUR_MS;
    world.clock.advance(364 * DAY);
    focus();
    await settled();
    expect(screen.getByText("a reply to it", { selector: "p.text" })).toBeDefined();
    expect(notices()).toEqual([]);
    world.clock.advance(3 * DAY);
    await post(a, g, "a post stays");
    await a.core.createObject(g, undefined, body("Message", { text: "a new message stays" }));
    // Bob's is the first device to sync.
    focus();
    await waitFor(() => expect(notices()).toEqual(["2 chat messages in Retention had been there longer than the group keeps them, and were deleted."]));
    await waitFor(() => expect(screen.queryByText("from long ago")).toBeNull());
    expect(screen.queryByText("a reply to it")).toBeNull();
    await settled();
    expect((await ofType(b, g, "Message")).map((m) => fields<Fields["Message"]>(m).text)).toEqual([]);
    // The other device's sync finds them gone and has nothing to tell.
    const theirs = await a.core.sync();
    expect(theirs.retention_swept).toEqual([]);
    expect((await ofType(a, g, "Message")).map((m) => fields<Fields["Message"]>(m).text)).toEqual(["a new message stays"]);
    // Told once, until dismissed.
    focus();
    await screen.findByText("a new message stays", { selector: "p.text" });
    expect(notices()).toHaveLength(1);
    fireEvent.click(notice(/chat messages/).getByRole("button", { name: "Dismiss" }));
    expect(notices()).toEqual([]);
    done();
  });

  it("F44 refused for good: a write the server does not take is told with the person's words, a note's writing with the note's text, and is undone here", async () => {
    const { a, b, g, B, done } = await pair("Refused");
    const list = await b.core.createObject(g, undefined, body("TodoList", { title: "Shopping" }));
    const mine = await post(b, g, "a post of Bob's");
    const note = await a.core.createObject(g, undefined, body("Note", { title: "Packing" }));
    await a.core.saveNote(g, note, "tent");
    await syncAll(a, b, a);
    open(b, `/g/${g}`);
    await screen.findByText("a post of Bob's");
    // Written while still a member, not sent yet: a new post, a change of the list's title, a delete of his own post, writing in Anna's note.
    await post(b, g, "written just before");
    await b.core.editObject(g, list, body("TodoList", { title: "Groceries" }));
    await b.core.deleteObject(g, mine);
    expect(await b.core.saveNote(g, note, "tent\nstove and two mugs")).toBe(true);
    await a.core.setMemberRole(g, B, "viewer");
    focus();
    await waitFor(() => expect(notices()).toHaveLength(4));
    // Each is told with what it was and, where there were any, the words that did not go: for the note, its text as Bob had it.
    expect(notices()).toEqual(
      expect.arrayContaining([
        expect.stringMatching(/^What you wrote in Refused was not accepted \(.+\), and is not there any more: “written just before”$/),
        expect.stringMatching(/^What you wrote in Refused was not accepted \(.+\), and is not there any more: “tent\nstove and two mugs”$/),
        expect.stringMatching(/^Your change in Refused was not accepted \(.+\), and is not there any more: “Groceries”$/),
        expect.stringMatching(/^Your delete in Refused was not accepted \(.+\): it is back\.$/),
      ]),
    );
    expect(await b.core.readNote(g, note)).toBe("tent");
    // What the browser holds is what the server has: nothing waits, the post is back, the new one is gone.
    await waitFor(() => expect(screen.getByText("a post of Bob's")).toBeDefined());
    expect(screen.queryByText("written just before")).toBeNull();
    expect((await b.core.listObjects(g)).some((o) => o.pending)).toBe(false);
    expect(fields<Fields["TodoList"]>(await b.core.readObject(g, list)).title).toBe("Shopping");
    // The sync did not fail over it, and the screen now reads only.
    expect(indicator().textContent).toBe("");
    await screen.findByText("You read this group only.");
    expect(screen.queryByRole("textbox", { name: "Write a post" })).toBeNull();
    done();
  });

  it("F79 a group that is gone: told once, still held and exported, until the person forgets it (F76, F89)", async () => {
    const { a, b, g, B, done } = await pair("Gone");
    const other = await newGroup(a, "Left behind");
    await addMember(a, b, other);
    await post(a, g, "what Bob still holds");
    await syncAll(a, b);
    open(b, "/");
    await screen.findByRole("link", { name: "Gone" });

    // An admin deletes one group and removes Bob from the other: each is told, in its own words.
    await a.core.deleteGroup(g);
    await a.core.removeMember(other, B);
    focus();
    await waitFor(() => expect(notices()).toHaveLength(2));
    expect(notices().sort()).toEqual(["Gone was deleted by an admin. What this browser holds of it is still here until you forget it.", "You are no longer in Left behind. What this browser holds of it is still here until you forget it."]);
    // Neither is in the list any more; a server's word deletes nothing on a device.
    await waitFor(() => expect(screen.queryByRole("link", { name: "Gone" })).toBeNull());
    expect((await ofType(b, g, "Post")).map((o) => fields<Fields["Post"]>(o).text)).toEqual(["what Bob still holds"]);

    // What is held can still be read, and nothing written to it.
    go(`/g/${g}`);
    await screen.findByText("what Bob still holds");
    expect(screen.getByText(/^This group is not yours any more\./)).toBeDefined();
    expect(screen.queryByRole("textbox", { name: "Write a post" })).toBeNull();
    // Exported: the core's bundle as it is, a ZIP by the name the core gives it.
    fireEvent.click(notice(/^Gone was deleted/).getByRole("button", { name: "Export it" }));
    await waitFor(() => expect(downloads).toHaveLength(1));
    const bundle = await b.core.exportGroup(g);
    expect(downloads[0]).toMatchObject({ name: bundle.file_name, type: "application/zip" });
    expect(bundle.file_name).toMatch(/^deappje-.*\.zip$/);
    const bytes = downloads[0].content as Uint8Array;
    expect([bytes[0], bytes[1], bytes.length > 100]).toEqual([0x50, 0x4b, true]);
    // The group's own settings export it too.
    go(`/g/${g}/settings`);
    fireEvent.click(await screen.findByRole("button", { name: "Export this group" }));
    await waitFor(() => expect(downloads).toHaveLength(2));
    expect(downloads[1].name).toBe(bundle.file_name);

    // Forgotten, the browser holds nothing of it; the other stays until it is forgotten too.
    fireEvent.click(notice(/^Gone was deleted/).getByRole("button", { name: "Forget it" }));
    await waitFor(() => expect(notices()).toEqual(["You are no longer in Left behind. What this browser holds of it is still here until you forget it."]));
    expect(await b.core.listObjects(g)).toEqual([]);
    expect((await failure(b.core.exportGroup(g))).kind).toBe("no_key");
    expect((await b.core.listObjects(other)).length).toBeGreaterThan(0);
    // The next sync says nothing again.
    focus();
    await settled();
    expect(notices()).toHaveLength(1);
    done();
  });

  it("F76 export: this group from its settings, everything from the device page, the core's bundle handed over as it is (F89)", async () => {
    const { a, g, done } = await pair("Export");
    await newGroup(a, "Another");
    await post(a, g, "in the export");
    await a.core.sync();
    open(a, `/g/${g}/settings`);
    fireEvent.click(await screen.findByRole("button", { name: "Export this group" }));
    await waitFor(() => expect(downloads).toHaveLength(1));
    const one = await a.core.exportGroup(g);
    expect(downloads[0]).toMatchObject({ name: one.file_name, type: one.mime_type });
    expect([one.mime_type, one.groups]).toEqual(["application/zip", 1]);
    expect((downloads[0].content as Uint8Array).length).toBe(one.bytes.length);
    // Without the server too: an export asks it nothing.
    world.server.setOffline(true);
    go("/browser");
    fireEvent.click(await screen.findByRole("button", { name: "Export everything" }));
    await waitFor(() => expect(downloads).toHaveLength(2));
    const all = await a.core.exportAll();
    world.server.setOffline(false);
    expect(downloads[1]).toMatchObject({ name: all.file_name, type: "application/zip" });
    expect(all.groups).toBe(2);
    const zip = downloads[1].content as Uint8Array;
    expect([zip[0], zip[1]]).toEqual([0x50, 0x4b]);
    expect(zip.length).toBeGreaterThan((downloads[0].content as Uint8Array).length);
    done();
  });

  it("F77 pairing: a device's pasted pairing code approves all its requests, and each refusal is said in words (F89)", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    const g1 = await newGroup(a, "First");
    const g2 = await newGroup(a, "Second");
    // Anna's second device signs in and registers; its code is what its own page shows.
    const a2 = await world.browser(A);
    const code = await a2.core.pairingCode();
    // The device, the hash of its key, and its pairing secret.
    expect(code).toMatch(new RegExp(`^deappje://pair/${await a2.core.deviceId()}/[0-9a-f]{64}/[0-9a-f]{64}$`));

    open(a, "/approvals");
    await screen.findByText("No device is waiting for keys.");
    const form = within(screen.getByRole("form", { name: "Approve a device by its pairing code" }));
    const paste = (text: string) => {
      fireEvent.change(form.getByLabelText("The device's pairing code"), { target: { value: text } });
      fireEvent.click(form.getByRole("button", { name: "Approve the device" }));
    };
    // What is no code, and a code of a device that has not asked yet.
    paste("https://example.com/not-a-code");
    expect((await screen.findByRole("alert")).textContent).toMatch(/^That is no pairing code\./);
    paste(code);
    await waitFor(() => expect(screen.getByRole("alert").textContent).toMatch(/^That device has not asked for keys\./));
    expect(await failure(a.core.approvePairing(code))).toMatchObject({ name: "PairingError", kind: "no_request" });

    // After its first sync it has asked, in both groups: one paste approves both.
    await a2.core.sync();
    focus();
    await waitFor(() => expect(screen.getAllByText("No invite vouches for it: paste its pairing code below.")).toHaveLength(2));
    expect(screen.queryByRole("button", { name: "Approve" })).toBeNull();
    paste(code);
    const fingerprint = await a2.core.fingerprint();
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe(`Approved: the web device ${fingerprint}, for 2 groups.`));
    expect(screen.queryByRole("alert")).toBeNull();
    await screen.findByText("No device is waiting for keys.");
    expect(form.getByLabelText("The device's pairing code")).toHaveProperty("value", "");
    expect(((await a2.core.sync()).keys_received).sort()).toEqual([g1, g2].sort());
    // A second paste finds nothing to approve; without the server it fails as the network does.
    paste(code);
    await waitFor(() => expect(screen.getByRole("alert").textContent).toMatch(/^That device has not asked for keys\./));
    world.server.setOffline(true);
    paste(code);
    await waitFor(() => expect(screen.getByRole("alert").textContent).toMatch(/unavailable/));
    world.server.setOffline(false);
    // Another key under the device's id: said with both fingerprints, and nothing approved.
    expect(pairingRefusal(Object.assign(new Error("mismatch"), { name: "PairingError", kind: "mismatch", shown: "aaaa-bbbb-cccc", offered: "dddd-eeee-ffff" }))).toBe(
      "The server offers another key for that device than the one its code was made from: the code says aaaa-bbbb-cccc, the server dddd-eeee-ffff. Nothing was approved.",
    );
    a.dispose();
    a2.dispose();
  });

  it("F39 one section's objects: a section reads the types it draws, and the general pool is the core's to write (F54)", async () => {
    const { a, b, g, done } = await pair("Sections");
    await post(a, g, "a post");
    await a.core.createObject(g, undefined, body("Message", { text: "a message" }));
    const list = await a.core.createObject(g, undefined, body("TodoList", { title: "A list" }));
    await a.core.createObject(g, list, body("TodoItem", { text: "an item", done: false, pos: 1 }));
    await syncAll(a, b);

    // What the core is asked for, per screen: the calls the shell makes.
    const asked: string[][] = [];
    const listObjectsOf = a.core.listObjectsOf.bind(a.core);
    const all = a.core.listObjects.bind(a.core);
    let unfiltered = 0;
    a.client.core.listObjectsOf = (group, types, parent) => {
      if (group === g) asked.push([...(types ?? [])]);
      return listObjectsOf(group, types, parent);
    };
    a.client.core.listObjects = (group) => {
      unfiltered += 1;
      return all(group);
    };

    open(a, `/g/${g}/chat`);
    await screen.findByText("a message", { selector: "p.text" });
    // The chat reads the messages and their photos, with the profiles every screen names people by; nothing else is opened.
    expect(asked.at(-1)).toEqual(["GroupProfile", "MemberProfile", "Message", "Photo"]);
    expect((await a.core.listObjectsOf(g, ["Message", "Photo"])).map((o) => o.body.type)).toEqual(["Message"]);
    go(`/g/${g}/lists/${list}`);
    await screen.findByRole("checkbox", { name: "an item" });
    expect(asked.at(-1)).toEqual(["GroupProfile", "MemberProfile", "TodoList", "TodoItem"]);
    expect((await a.core.listObjectsOf(g, ["TodoItem"], list)).map((o) => fields<Fields["TodoItem"]>(o).text)).toEqual(["an item"]);
    go(`/g/${g}/members`);
    await screen.findByRole("list", { name: "Members" });
    expect(asked.at(-1)).toEqual(["GroupProfile", "MemberProfile"]);
    // No screen reads everything and filters it.
    expect(unfiltered).toBe(0);
    expect(asked.every((types) => types.length > 0)).toBe(true);

    // The general pool: both devices need it before either has synced, and there is one, titled by the core.
    go(`/g/${g}/money`);
    await screen.findByRole("link", { name: "General" });
    const general = a.core.generalPoolId(g);
    expect(await a.core.readObject(g, general)).toBeUndefined();
    expect(await b.core.ensureGeneralPool(g)).toBe(general);
    fireEvent.click(screen.getByRole("link", { name: "General" }));
    const form = within(await screen.findByRole("form", { name: "A new expense" }));
    fireEvent.change(form.getByLabelText("What for"), { target: { value: "coffee" } });
    fireEvent.change(form.getByLabelText("Amount"), { target: { value: "6" } });
    fireEvent.click(form.getByRole("button", { name: "Add the expense" }));
    await screen.findByText("coffee", { selector: "strong" });
    await settled();
    await syncAll(b, a, b);
    for (const by of [a, b]) {
      expect((await by.core.listObjectsOf(g, ["ExpensePool"])).map((o) => [o.id, fields<Fields["ExpensePool"]>(o).title, o.pending])).toEqual([[general, "General", false]]);
      expect((await by.core.listObjectsOf(g, ["Expense"], general)).map((o) => fields<Fields["Expense"]>(o).description)).toEqual(["coffee"]);
    }
    done();
  });
});
