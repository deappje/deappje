// @vitest-environment jsdom
import { cleanup, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { TimelineEntry } from "./core";
import { body } from "./core/objects";
import { addMember, type Browser, HOUR_MS, newGroup, post, profile, syncAll, World } from "./core/testing";
import { PAGE } from "./screens/group/Timeline";
import { focus, indicator, leave, open, PNG } from "./screens/testing";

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
});
