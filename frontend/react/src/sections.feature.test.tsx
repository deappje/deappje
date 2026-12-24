// @vitest-environment jsdom
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { body, type Fields } from "./core/objects";
import { addMember, type Browser, failure, fields, newGroup, ofType, syncAll, World } from "./core/testing";
import { fixedImage } from "./media/testing";
import { formatAmount } from "./screens/group/amounts";
import { focus, indicator, leave, open, PNG } from "./screens/testing";

// Feature suite, "Screens", the sections of a group (F67-F69, F80-F84 of
// docs/01-deappje/03-testing.md): each rendered by the app's own routes
// over a real client on the wasm ModelServer.

let world: World;
beforeAll(async () => {
  world = await World.open(67);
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

/** The open section, apart from the list of sections beside it. */
const section = () => within(document.querySelector("section.section") as HTMLElement);

/** What the other device has after its sync. */
async function seenBy(b: Browser, g: string, type: Parameters<typeof ofType>[2]) {
  await b.core.sync();
  return ofType(b, g, type);
}

describe("sections", () => {
  it("F67 chat: messages oldest first; a reply shows its parent's excerpt; edit and delete on own messages only", async () => {
    const { a, b, g, A, done } = await pair("Chatty");
    const m1 = await a.core.createObject(g, undefined, body("Message", { text: "hello" }));
    await syncAll(a, b);
    const m2 = await b.core.createObject(g, m1, body("Message", { text: "hi back", reply_to: m1 }));
    await syncAll(b, a);
    const long = `${"a long message ".repeat(8)}that goes on`;
    const m3 = await a.core.createObject(g, undefined, body("Message", { text: long }));
    await syncAll(a, b);

    open(a, `/g/${g}/chat`);
    await screen.findByText("hello");
    const texts = () => [...document.querySelectorAll("ol.messages > li")].map((li) => li.querySelector("p.text")?.textContent);
    const message = (text: string) => within(screen.getByText(text, { selector: "p.text" }).closest("li") as HTMLElement);
    expect(texts()).toEqual(["hello", "hi back", long]);

    // The reply carries the start of the message it answers, and whose it is.
    expect(message("hi back").getByText("Anna: hello")).toBeDefined();
    expect(message("hello").queryByText(/^Anna: /)).toBeNull();
    expect(message("hi back").getByText(/^Bob · /)).toBeDefined();

    // Edit and delete on one's own only.
    for (const own of ["hello", long]) {
      expect(message(own).getByRole("button", { name: "Edit" })).toBeDefined();
      expect(message(own).getByRole("button", { name: "Delete" })).toBeDefined();
    }
    expect(message("hi back").queryByRole("button", { name: "Edit" })).toBeNull();
    expect(message("hi back").queryByRole("button", { name: "Delete" })).toBeNull();

    // A new message goes to the end.
    fireEvent.change(screen.getByRole("textbox", { name: "Write a message" }), { target: { value: "fourth" } });
    fireEvent.click(screen.getByRole("button", { name: "Send" }));
    await waitFor(() => expect(texts()).toEqual(["hello", "hi back", long, "fourth"]));
    expect(screen.getByRole("textbox", { name: "Write a message" })).toHaveProperty("value", "");
    await settled();

    // A reply from the screen: to Bob's reply, so into the thread of the first message; a long text is cut.
    fireEvent.click(message("hi back").getByRole("button", { name: "Reply" }));
    expect(screen.getByText(/^Replying to Bob: hi back/)).toBeDefined();
    fireEvent.change(screen.getByRole("textbox", { name: "Write a message" }), { target: { value: "sure" } });
    fireEvent.click(screen.getByRole("button", { name: "Send" }));
    await waitFor(() => expect(texts()).toEqual(["hello", "hi back", long, "fourth", "sure"]));
    expect(message("sure").getByText("Bob: hi back")).toBeDefined();
    expect(screen.queryByText(/^Replying to/)).toBeNull();
    await settled();
    fireEvent.click(message(long).getByRole("button", { name: "Reply" }));
    expect(screen.getByText(new RegExp(`^Replying to Anna: ${long.slice(0, 80)}…`))).toBeDefined();
    fireEvent.click(screen.getByRole("button", { name: "Cancel the reply" }));
    expect(screen.queryByText(/^Replying to/)).toBeNull();
    const seen = await seenBy(b, g, "Message");
    const sure = seen.find((m) => fields<Fields["Message"]>(m).text === "sure")!;
    expect(sure).toMatchObject({ parent_id: m1, author: A, body: { fields: { reply_to: m2 } } });
    expect(seen.find((m) => fields<Fields["Message"]>(m).text === "fourth")!.parent_id).toBeUndefined();

    // An edit of one's own shows wherever the message is quoted.
    fireEvent.click(message("hello").getByRole("button", { name: "Edit" }));
    fireEvent.change(screen.getByRole("textbox", { name: "Edit the message" }), { target: { value: "hello, all" } });
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await screen.findByText("hello, all", { selector: "p.text" });
    expect(message("hi back").getByText("Anna: hello, all")).toBeDefined();
    expect(message("hello, all").getByText(/\(edited\)/)).toBeDefined();
    await settled();

    // A delete of one's own; what Bob wrote meanwhile arrives at the next sync.
    fireEvent.click(message(long).getByRole("button", { name: "Delete" }));
    await waitFor(() => expect(texts()).toEqual(["hello, all", "hi back", "fourth", "sure"]));
    await settled();
    await b.core.sync();
    expect(await b.core.readObject(g, m3)).toBeUndefined();
    expect(fields<Fields["Message"]>(await b.core.readObject(g, m1)).text).toBe("hello, all");
    await b.core.createObject(g, undefined, body("Message", { text: "from Bob, last" }));
    await b.core.sync();
    focus();
    await waitFor(() => expect(texts()).toEqual(["hello, all", "hi back", "fourth", "sure", "from Bob, last"]));
    expect(message("from Bob, last").getByText(/^Bob · /)).toBeDefined();

    // A thread's first message takes its replies along: the screen says so first, and only then deletes.
    fireEvent.click(message("fourth").getByRole("button", { name: "Delete" }));
    await waitFor(() => expect(texts()).toEqual(["hello, all", "hi back", "sure", "from Bob, last"]));
    expect(screen.queryByRole("alert")).toBeNull();
    await settled();
    fireEvent.click(message("hello, all").getByRole("button", { name: "Delete" }));
    expect(screen.getByRole("alert").textContent).toMatch(/^The replies to this message are deleted with it\./);
    expect(texts()).toEqual(["hello, all", "hi back", "sure", "from Bob, last"]);
    fireEvent.click(message("hello, all").getByRole("button", { name: "Keep" }));
    expect(screen.queryByRole("alert")).toBeNull();
    expect((await ofType(a, g, "Message")).map((m) => m.id)).toContain(m1);
    fireEvent.click(message("hello, all").getByRole("button", { name: "Delete" }));
    fireEvent.click(message("hello, all").getByRole("button", { name: "Delete it and its replies" }));
    await waitFor(() => expect(texts()).toEqual(["from Bob, last"]));
    await settled();
    await b.core.sync();
    expect((await ofType(b, g, "Message")).map((m) => fields<Fields["Message"]>(m).text)).toEqual(["from Bob, last"]);
    done();
  });

  it("F68 photos: albums with their covers; a photo added to an album shows in it; setting the cover changes the album's tile", async () => {
    const { a, b, g, B, done } = await pair("Albums");
    open(a, `/g/${g}/photos`);
    await screen.findByText("No albums yet.");

    // A new album: a tile with its title and no cover, since it names none.
    fireEvent.change(screen.getByRole("textbox", { name: "A new album's title" }), { target: { value: "Summer" } });
    fireEvent.click(screen.getByRole("button", { name: "Create" }));
    const tile = await screen.findByRole("link", { name: "Summer" });
    const album = (await ofType(a, g, "Album"))[0].id;
    expect(tile.getAttribute("href")).toBe(`/g/${g}/photos/${album}`);
    expect(tile.querySelector("img")).toBeNull();
    await settled();

    // The album opens at its own path; a picked image is added to it and shows in it.
    fireEvent.click(tile);
    expect(window.location.pathname).toBe(`/g/${g}/photos/${album}`);
    expect(screen.getByRole("heading", { name: "Summer", level: 3 })).toBeDefined();
    expect(screen.getByText("No photos in this album yet.")).toBeDefined();
    fireEvent.change(screen.getByLabelText("Add photos"), { target: { files: [fixedImage(1600, 1200)] } });
    await waitFor(() => expect(screen.getAllByRole("img", { name: "Photo" })).toHaveLength(1));
    await settled();
    const mine = (await ofType(a, g, "Photo"))[0];
    expect(mine).toMatchObject({ parent_id: album, pending: false });
    expect(fields<Fields["Photo"]>(mine).full?.slot).toBe("full");

    // Another member's photo in the album arrives with a sync.
    await b.core.sync();
    const theirs = await b.core.createObject(g, album, body("Photo", { width: 1, height: 1, caption: "hills", thumbnail: [...PNG] }));
    await b.core.sync();
    focus();
    const hills = await screen.findByRole("img", { name: "hills" });
    expect(screen.getAllByRole("img")).toHaveLength(2);
    expect(screen.queryByText("Cover")).toBeNull();

    // A photo at full size, with its caption, its comments and its reactions; from there it becomes the cover.
    const shown: Blob[] = [];
    URL.createObjectURL = (blob: Blob) => `blob:test/${shown.push(blob)}`;
    URL.revokeObjectURL = () => {};
    fireEvent.click(hills.closest("a")!);
    expect(window.location.pathname).toBe(`/g/${g}/photos/${album}/${theirs}`);
    expect(screen.getByText("hills", { selector: "p.text" })).toBeDefined();
    expect(screen.getByText(/^Bob · /)).toBeDefined();
    expect(screen.getByRole("group", { name: "React" })).toBeDefined();
    fireEvent.change(screen.getByRole("textbox", { name: "Write a comment" }), { target: { value: "where is this?" } });
    fireEvent.click(screen.getByRole("button", { name: "Comment" }));
    await screen.findByText("where is this?");
    await settled();
    fireEvent.click(screen.getByRole("button", { name: "React with 😮" }));
    await waitFor(() => expect(within(screen.getByRole("list", { name: "Reactions" })).getByRole("listitem").textContent).toBe("😮 Anna"));
    await settled();
    fireEvent.click(screen.getByRole("button", { name: "Use as the cover" }));
    await screen.findByText("This is the album's cover.");
    await settled();
    expect(fields<Fields["Album"]>(await a.core.readObject(g, album))).toEqual({ title: "Summer", cover_photo_id: theirs });

    // The album's tile now shows that photo; the album marks it.
    fireEvent.click(screen.getByRole("link", { name: "Summer" }));
    expect(window.location.pathname).toBe(`/g/${g}/photos/${album}`);
    expect(within(screen.getByRole("img", { name: "hills" }).closest("li") as HTMLElement).getByText("Cover")).toBeDefined();
    fireEvent.click(screen.getByRole("link", { name: "Albums" }));
    const cover = () => screen.getByRole("link", { name: "Summer" }).querySelector("img")?.getAttribute("src");
    expect(cover()).toBe(`data:image/png;base64,${btoa(String.fromCharCode(...PNG))}`);

    // Setting another cover changes the tile, on the other device too.
    fireEvent.click(screen.getByRole("link", { name: "Summer" }));
    fireEvent.click(screen.getByRole("img", { name: "Photo" }).closest("a")!);
    expect(window.location.pathname).toBe(`/g/${g}/photos/${album}/${mine.id}`);
    fireEvent.click(screen.getByRole("button", { name: "Use as the cover" }));
    await screen.findByText("This is the album's cover.");
    await settled();
    fireEvent.click(screen.getByRole("link", { name: "Albums" }));
    expect(cover()).toBe(`data:application/octet-stream;base64,${btoa(String.fromCharCode(...fields<Fields["Photo"]>(mine).thumbnail))}`);
    const seen = await seenBy(b, g, "Album");
    expect(seen.map((o) => fields<Fields["Album"]>(o))).toEqual([{ title: "Summer", cover_photo_id: mine.id }]);
    expect((await ofType(b, g, "Photo")).map((p) => p.parent_id)).toEqual([album, album]);
    expect((await ofType(b, g, "Comment")).map((c) => [c.parent_id, c.author === B])).toEqual([[theirs, false]]);
    done();
  });

  it("F69 lists: a todo list's items in pos order; a tick toggles; a reorder holds after a sync", async () => {
    const { a, b, g, B, done } = await pair("Todos");
    const list = await a.core.createObject(g, undefined, body("TodoList", { title: "Shopping" }));
    // Written out of order: the positions order the list, not the times.
    const bread = await a.core.createObject(g, list, body("TodoItem", { text: "bread", done: false, pos: 3 }));
    const milk = await a.core.createObject(g, list, body("TodoItem", { text: "milk", done: false, pos: 1 }));
    const eggs = await a.core.createObject(g, list, body("TodoItem", { text: "eggs", done: false, pos: 2 }));
    await syncAll(a, b);

    open(a, `/g/${g}/lists`);
    fireEvent.click(await screen.findByRole("link", { name: "Shopping" }));
    expect(window.location.pathname).toBe(`/g/${g}/lists/${list}`);
    expect(screen.getByRole("heading", { name: "Shopping", level: 3 })).toBeDefined();
    const shown = () => screen.getAllByRole("checkbox").map((c) => c.closest("label")!.textContent);
    expect(shown()).toEqual(["milk", "eggs", "bread"]);
    const item = async (by: Browser, id: string) => fields<Fields["TodoItem"]>(await by.core.readObject(g, id));
    const order = async (by: Browser) =>
      (await ofType(by, g, "TodoItem"))
        .map((o) => fields<Fields["TodoItem"]>(o))
        .sort((x, y) => x.pos - y.pos)
        .map((f) => f.text);

    // A tick toggles, here and on the other device.
    fireEvent.click(screen.getByRole("checkbox", { name: "eggs" }));
    await waitFor(() => expect(screen.getByRole("checkbox", { name: "eggs" })).toHaveProperty("checked", true));
    expect(screen.getByRole("checkbox", { name: "milk" })).toHaveProperty("checked", false);
    await settled();
    await b.core.sync();
    expect((await item(b, eggs)).done).toBe(true);
    fireEvent.click(screen.getByRole("checkbox", { name: "eggs" }));
    await waitFor(() => expect(screen.getByRole("checkbox", { name: "eggs" })).toHaveProperty("checked", false));
    await settled();
    await b.core.sync();
    expect((await item(b, eggs)).done).toBe(false);
    // The other device's tick arrives with a sync.
    await b.core.editObject(g, milk, body("TodoItem", { ...(await item(b, milk)), done: true }));
    await b.core.sync();
    focus();
    await waitFor(() => expect(screen.getByRole("checkbox", { name: "milk" })).toHaveProperty("checked", true));

    // A reorder: one item's position, between its new neighbours; it holds after a sync, on both devices.
    expect(screen.getByRole("button", { name: "Move milk up" })).toHaveProperty("disabled", true);
    expect(screen.getByRole("button", { name: "Move bread down" })).toHaveProperty("disabled", true);
    fireEvent.click(screen.getByRole("button", { name: "Move bread up" }));
    await waitFor(() => expect(shown()).toEqual(["milk", "bread", "eggs"]));
    await settled();
    expect((await item(a, bread)).pos).toBe(1.5);
    expect([(await item(a, milk)).pos, (await item(a, eggs)).pos]).toEqual([1, 2]);
    await b.core.sync();
    expect(await order(b)).toEqual(["milk", "bread", "eggs"]);
    focus();
    await settled();
    expect(shown()).toEqual(["milk", "bread", "eggs"]);
    fireEvent.click(screen.getByRole("button", { name: "Move bread up" }));
    await waitFor(() => expect(shown()).toEqual(["bread", "milk", "eggs"]));
    await settled();
    fireEvent.click(screen.getByRole("button", { name: "Move bread down" }));
    await waitFor(() => expect(shown()).toEqual(["milk", "bread", "eggs"]));
    await settled();
    fireEvent.click(screen.getByRole("button", { name: "Move bread down" }));
    await waitFor(() => expect(shown()).toEqual(["milk", "eggs", "bread"]));
    await settled();
    await b.core.sync();
    expect(await order(b)).toEqual(["milk", "eggs", "bread"]);
    expect(await ofType(b, g, "TodoItem")).toHaveLength(3);

    // A new item goes to the end; who does it and when it is due are the item's.
    fireEvent.change(screen.getByRole("textbox", { name: "A new item" }), { target: { value: "butter" } });
    fireEvent.click(screen.getByRole("button", { name: "Add" }));
    await waitFor(() => expect(shown()).toEqual(["milk", "eggs", "bread", "butter"]));
    await settled();
    expect(within(screen.getByRole("combobox", { name: "Who does butter" })).getAllByRole("option").map((o) => o.textContent)).toEqual(["Nobody", "Anna", "Bob"]);
    fireEvent.change(screen.getByRole("combobox", { name: "Who does butter" }), { target: { value: B } });
    await waitFor(() => expect(screen.getByRole("combobox", { name: "Who does butter" })).toHaveProperty("value", B));
    await settled();
    fireEvent.change(screen.getByLabelText("When butter is due"), { target: { value: "2026-12-24" } });
    await waitFor(() => expect(screen.getByLabelText("When butter is due")).toHaveProperty("value", "2026-12-24"));
    await settled();
    const butter = (await seenBy(b, g, "TodoItem")).map((o) => fields<Fields["TodoItem"]>(o)).find((f) => f.text === "butter");
    expect(butter).toEqual({ text: "butter", done: false, assignee: B, due: Date.UTC(2026, 11, 24), pos: 4 });

    // An item's words are changed in place.
    fireEvent.click(screen.getByRole("button", { name: "Edit milk" }));
    fireEvent.change(screen.getByRole("textbox", { name: "What milk says" }), { target: { value: "oat milk" } });
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(shown()).toEqual(["oat milk", "eggs", "bread", "butter"]));
    await settled();
    expect((await seenBy(b, g, "TodoItem")).map((o) => fields<Fields["TodoItem"]>(o).text).sort()).toEqual(["bread", "butter", "eggs", "oat milk"]);

    // An item deleted is gone from the list; the list deleted takes its items along.
    fireEvent.click(screen.getByRole("button", { name: "Delete eggs" }));
    await waitFor(() => expect(shown()).toEqual(["oat milk", "bread", "butter"]));
    await settled();
    fireEvent.click(screen.getByRole("button", { name: "Delete the list" }));
    await screen.findByText("No lists yet.");
    expect(window.location.pathname).toBe(`/g/${g}/lists`);
    await settled();
    expect(await seenBy(b, g, "TodoItem")).toEqual([]);
    expect(await ofType(b, g, "TodoList")).toEqual([]);
    done();
  });

  it("F80 notes: the notes by title; an edit saved on one device and another on a second merge after both sync; the editor's session spans a sync (F38)", async () => {
    const { a, b, g, done } = await pair("Notes");
    await a.core.createObject(g, undefined, body("Note", { title: "Zebra crossing" }));
    await a.core.createObject(g, undefined, body("Note", { title: "Agenda" }));
    await syncAll(a, b);

    open(a, `/g/${g}/notes`);
    await screen.findByRole("link", { name: "Agenda" });
    const titles = () => within(section().getByRole("list")).getAllByRole("link").map((l) => l.textContent);
    expect(titles()).toEqual(["Agenda", "Zebra crossing"]);

    // A new note opens in its editor, at its own path.
    fireEvent.change(screen.getByRole("textbox", { name: "A new note's title" }), { target: { value: "Plan" } });
    fireEvent.click(screen.getByRole("button", { name: "Create" }));
    await screen.findByRole("heading", { name: "Plan", level: 3 });
    const n = (await ofType(a, g, "Note")).find((o) => fields<Fields["Note"]>(o).title === "Plan")!.id;
    expect(window.location.pathname).toBe(`/g/${g}/notes/${n}`);
    const editor = () => screen.getByRole("textbox", { name: "The note" }) as HTMLTextAreaElement;
    const type = (text: string) => fireEvent.change(editor(), { target: { value: text } });
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    expect(editor().value).toBe("");

    // Saved, the text is the note's on the other device.
    type("milk\n");
    expect(screen.getByRole("status").textContent).toBe("Not saved yet");
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    await settled();
    await b.core.sync();
    expect(await b.core.readNote(g, n)).toBe("milk\n");

    // By title, the new one among them; opened again, it holds what was saved.
    fireEvent.click(section().getByRole("link", { name: "Notes" }));
    expect(titles()).toEqual(["Agenda", "Plan", "Zebra crossing"]);
    fireEvent.click(screen.getByRole("link", { name: "Plan" }));
    await waitFor(() => expect(editor().value).toBe("milk\n"));

    // Each device saves an edit of its own before it has the other's; after both sync they are one text.
    expect(await b.core.saveNote(g, n, "bread\nmilk\n")).toBe(true);
    type("milk\neggs\n");
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    await settled();
    await b.core.sync();
    focus();
    await waitFor(() => expect(editor().value).toBe("bread\nmilk\neggs\n"));
    await b.core.sync();
    expect(await b.core.readNote(g, n)).toBe("bread\nmilk\neggs\n");
    expect(await a.core.readNote(g, n)).toBe("bread\nmilk\neggs\n");

    // The editor's session stays open across a sync (F38): what Bob wrote arrives under text Anna has typed
    // and not saved; her save writes against what her session stands on, so both are kept.
    type("bread\nmilk\neggs\nbutter\n");
    await b.core.saveNote(g, n, "jam\nbread\nmilk\neggs\n");
    await b.core.sync();
    focus();
    await waitFor(() => expect(indicator().textContent).toBe(""));
    await waitFor(async () => expect(await a.core.readNote(g, n)).toBe("jam\nbread\nmilk\neggs\n"));
    // Her text is still hers, unsaved, as she typed it.
    expect(editor().value).toBe("bread\nmilk\neggs\nbutter\n");
    expect(screen.getByRole("status").textContent).toBe("Not saved yet");
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    // Saved, the editor shows the merged note.
    await waitFor(() => expect(editor().value).toBe("jam\nbread\nmilk\neggs\nbutter\n"));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    await settled();
    await b.core.sync();
    expect(await b.core.readNote(g, n)).toBe("jam\nbread\nmilk\neggs\nbutter\n");

    // Typed on while a save runs: the editor keeps what she typed, saves again from the session it had,
    // and nothing is written twice.
    const merged = "jam\nbread\nmilk\neggs\nbutter\n";
    type(`${merged}tea\n`);
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    type(`${merged}tea\nhoney\n`);
    await waitFor(async () => expect(await a.core.readNote(g, n)).toBe(`${merged}tea\n`));
    expect(editor().value).toBe(`${merged}tea\nhoney\n`);
    await waitFor(() => expect(screen.getByRole("button", { name: "Save" })).toHaveProperty("disabled", false));
    expect(screen.getByRole("status").textContent).toBe("Not saved yet");
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    await settled();
    expect(editor().value).toBe(`${merged}tea\nhoney\n`);
    await b.core.sync();
    expect(await b.core.readNote(g, n)).toBe(`${merged}tea\nhoney\n`);
    // Leaving the field saves too.
    type(`${merged}tea\nhoney\nsugar\n`);
    fireEvent.blur(editor());
    await waitFor(async () => expect(await a.core.readNote(g, n)).toBe(`${merged}tea\nhoney\nsugar\n`));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    type(`${merged}tea\nhoney\n`);
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    await settled();

    // Leaving the editor ends the session: what was typed is the note's.
    type(`${merged}tea\nhoney\nleft unsaved\n`);
    fireEvent.click(section().getByRole("link", { name: "Notes" }));
    await waitFor(async () => expect(await a.core.readNote(g, n)).toBe(`${merged}tea\nhoney\nleft unsaved\n`));

    // The title is the note's own field; the note deleted takes its updates along.
    fireEvent.click(screen.getByRole("link", { name: "Plan" }));
    await waitFor(() => expect(editor().value).toBe(`${merged}tea\nhoney\nleft unsaved\n`));
    fireEvent.click(screen.getByRole("button", { name: "Rename the note" }));
    fireEvent.change(screen.getByRole("textbox", { name: "The note's title" }), { target: { value: "Breakfast" } });
    fireEvent.click(screen.getByRole("button", { name: "Save the title" }));
    await screen.findByRole("heading", { name: "Breakfast", level: 3 });
    await settled();
    await b.core.sync();
    expect(fields<Fields["Note"]>(await b.core.readObject(g, n)).title).toBe("Breakfast");
    expect(await b.core.readNote(g, n)).toBe(`${merged}tea\nhoney\nleft unsaved\n`);
    fireEvent.click(screen.getByRole("button", { name: "Delete the note" }));
    await waitFor(() => expect(titles()).toEqual(["Agenda", "Zebra crossing"]));
    expect(window.location.pathname).toBe(`/g/${g}/notes`);
    await settled();
    await b.core.sync();
    expect(await b.core.readObject(g, n)).toBeUndefined();
    expect(await ofType(b, g, "NoteUpdate")).toEqual([]);
    done();
  });

  it("F80 notes, a viewer: the note is shown as its text and nothing is written", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Read only");
    await addMember(a, b, g, "viewer");
    const n = await a.core.createObject(g, undefined, body("Note", { title: "Plan" }));
    await a.core.saveNote(g, n, "milk\n");
    await syncAll(a, b);

    open(b, `/g/${g}/notes/${n}`);
    // The note's text, and no editor to change it in.
    const text = () => screen.getByLabelText("The note").textContent;
    await waitFor(() => expect(text()).toBe("milk\n"));
    expect(screen.queryByRole("textbox")).toBeNull();
    expect(screen.getByText("You read this group only.")).toBeDefined();
    expect(section().queryByRole("button")).toBeNull();
    // The core refuses a viewer's session like every write of theirs, before the outbox:
    // nothing waits to be sent, and the group goes on syncing.
    expect(await failure(b.core.saveNote(g, n, "milk\neggs\n"))).toMatchObject({ kind: "forbidden" });
    expect((await b.core.listObjects(g)).some((o) => o.pending)).toBe(false);
    expect((await b.core.sync()).failures).toEqual([]);
    expect(await b.core.readNote(g, n)).toBe("milk\n");
    // What a member writes still reaches the viewer's screen.
    await a.core.saveNote(g, n, "milk\nbread\n");
    await a.core.sync();
    focus();
    await waitFor(() => expect(text()).toBe("milk\nbread\n"));
    a.dispose();
    b.dispose();
  });

  it("F80 notes, a save that fails: the text stays in the editor, unsaved, and is saved when it can be", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    const g = await newGroup(a, "Signed out");
    const n = await a.core.createObject(g, undefined, body("Note", { title: "Plan" }));
    await a.core.saveNote(g, n, "milk\n");
    await a.core.sync();

    open(a, `/g/${g}/notes/${n}`);
    const editor = () => screen.getByRole("textbox", { name: "The note" }) as HTMLTextAreaElement;
    await waitFor(() => expect(editor().value).toBe("milk\n"));
    await settled();
    // The session ends under the editor: the core refuses the save.
    await a.core.logout();
    fireEvent.change(editor(), { target: { value: "milk\neggs\n" } });
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(section().getByText(/not signed in/i)).toBeDefined());
    expect(editor().value).toBe("milk\neggs\n");
    expect(screen.getByRole("status").textContent).toBe("Not saved yet");
    expect(await a.core.readNote(g, n)).toBe("milk\n");
    // A sync that comes by does not take the text for saved either.
    focus();
    await waitFor(() => expect(indicator().textContent).not.toBe("syncing…"));
    expect(screen.getByRole("status").textContent).toBe("Not saved yet");
    expect(editor().value).toBe("milk\neggs\n");
    // Signed in again, the same text is saved as it stands.
    world.server.signIn("tok-again", A);
    await a.core.setSessionToken("tok-again");
    expect((await a.core.restoreSession())?.id).toBe(A);
    await waitFor(() => expect(screen.getByRole("button", { name: "Save" })).toHaveProperty("disabled", false));
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Saved"));
    expect(await a.core.readNote(g, n)).toBe("milk\neggs\n");
    expect(editor().value).toBe("milk\neggs\n");
    a.dispose();
  });

  it("F81 calendar: events by date; a form whose end is before its start is refused before anything is written", async () => {
    const { a, b, g, done } = await pair("Calendar");
    const at = (local: string) => new Date(local).getTime();
    const HOUR = 3_600_000;
    // Written out of order: the dates order the calendar.
    const dinner = await a.core.createObject(g, undefined, body("Event", { title: "Dinner", starts: at("2026-12-24T18:00"), ends: at("2026-12-24T20:00"), all_day: false, location: "The Pub", yearly: false, geo: { lat: 52.37, lng: 4.9 } }));
    await a.core.createObject(g, undefined, body("Event", { title: "Market", starts: Date.UTC(2026, 11, 20), ends: Date.UTC(2026, 11, 21), all_day: true, location: "", yearly: false }));
    await a.core.createObject(g, undefined, body("Event", { title: "Drinks", starts: at("2026-12-24T16:00"), ends: at("2026-12-24T17:00"), all_day: false, location: "", yearly: false }));
    await syncAll(a, b);

    open(a, `/g/${g}/calendar/2026-12`);
    await screen.findByText("Dinner");
    /** The calendar as it reads: each date with the events under it. */
    const calendar = () => [...document.querySelectorAll("section.day")].map((day) => [day.querySelector("time")!.getAttribute("datetime"), ...[...day.querySelectorAll("li strong")].map((e) => e.textContent)]);
    expect(calendar()).toEqual([
      ["2026-12-20", "Market"],
      ["2026-12-24", "Drinks", "Dinner"],
    ]);
    const entry = (title: string) => within(screen.getByText(title, { selector: "strong" }).closest("li") as HTMLElement);
    expect(entry("Market").getByText("All day")).toBeDefined();
    expect(entry("Dinner").getByText(/ · The Pub$/)).toBeDefined();

    // A new event whose end is before its start: refused in the form, nothing written.
    const form = () => within(screen.getByRole("form", { name: "A new event" }));
    const fill = (f: ReturnType<typeof within>, values: Record<string, string>) => {
      for (const [label, value] of Object.entries(values)) fireEvent.change(f.getByLabelText(label), { target: { value } });
    };
    fill(form(), { Title: "Concert", Starts: "2026-12-22T20:00", Ends: "2026-12-22T19:00", Where: "The Hall" });
    fireEvent.click(form().getByRole("button", { name: "Add the event" }));
    expect(screen.getByRole("alert").textContent).toBe("The event ends before it starts.");
    expect(form().getByLabelText("Ends").getAttribute("aria-invalid")).toBe("true");
    expect(await ofType(a, g, "Event")).toHaveLength(3);
    expect((await a.core.listObjects(g)).some((o) => o.pending)).toBe(false);
    expect(calendar().flat()).not.toContain("Concert");
    // Corrected, it is written and stands at its date.
    fill(form(), { Ends: "2026-12-22T23:00" });
    fireEvent.click(form().getByRole("button", { name: "Add the event" }));
    await waitFor(() =>
      expect(calendar()).toEqual([
        ["2026-12-20", "Market"],
        ["2026-12-22", "Concert"],
        ["2026-12-24", "Drinks", "Dinner"],
      ]),
    );
    expect(screen.queryByRole("alert")).toBeNull();
    expect(form().getByLabelText("Title")).toHaveProperty("value", "");
    await settled();
    const concert = (await seenBy(b, g, "Event")).map((o) => fields<Fields["Event"]>(o)).find((f) => f.title === "Concert");
    expect(concert).toEqual({ title: "Concert", starts: at("2026-12-22T20:00"), ends: at("2026-12-22T23:00"), all_day: false, location: "The Hall", yearly: false });

    // An edit opens the form with the event in it; an end moved before the start is refused the same way.
    fireEvent.click(entry("Dinner").getByRole("button", { name: "Edit Dinner" }));
    const edit = () => within(screen.getByRole("form", { name: "Edit Dinner" }));
    expect(edit().getByLabelText("Title")).toHaveProperty("value", "Dinner");
    expect(edit().getByLabelText("Starts")).toHaveProperty("value", "2026-12-24T18:00");
    expect(edit().getByLabelText("Ends")).toHaveProperty("value", "2026-12-24T20:00");
    expect(edit().getByLabelText("Where")).toHaveProperty("value", "The Pub");
    const before = await a.core.readObject(g, dinner);
    fill(edit(), { Ends: "2026-12-24T17:59" });
    fireEvent.click(edit().getByRole("button", { name: "Save the event" }));
    expect(screen.getByRole("alert").textContent).toBe("The event ends before it starts.");
    expect(await a.core.readObject(g, dinner)).toEqual(before);
    fill(edit(), { Title: "Christmas dinner", Starts: "2026-12-25T17:00", Ends: "2026-12-25T21:30" });
    fireEvent.click(edit().getByRole("button", { name: "Save the event" }));
    await waitFor(() =>
      expect(calendar()).toEqual([
        ["2026-12-20", "Market"],
        ["2026-12-22", "Concert"],
        ["2026-12-24", "Drinks"],
        ["2026-12-25", "Christmas dinner"],
      ]),
    );
    expect(screen.queryByRole("form", { name: "Edit Dinner" })).toBeNull();
    await settled();
    await b.core.sync();
    // What the form does not show stays as it was: the place on the map.
    expect(fields<Fields["Event"]>(await b.core.readObject(g, dinner))).toEqual({ title: "Christmas dinner", starts: at("2026-12-25T17:00"), ends: at("2026-12-25T17:00") + 4.5 * HOUR, all_day: false, location: "The Pub", yearly: false, geo: { lat: 52.37, lng: 4.9 } });

    // An all-day event is its days, whoever looks; a yearly one says so.
    fireEvent.click(form().getByLabelText("All day"));
    expect(form().getByLabelText("Starts").getAttribute("type")).toBe("date");
    fill(form(), { Title: "Mum", Starts: "2026-12-21", Ends: "2026-12-20" });
    fireEvent.click(form().getByLabelText("Every year"));
    fireEvent.click(form().getByRole("button", { name: "Add the event" }));
    expect(screen.getByRole("alert").textContent).toBe("The event ends before it starts.");
    fill(form(), { Ends: "" });
    fireEvent.click(form().getByRole("button", { name: "Add the event" }));
    await waitFor(() => expect(calendar()[1]).toEqual(["2026-12-21", "Mum"]));
    expect(entry("Mum").getByText("All day · every year")).toBeDefined();
    await settled();
    const mum = (await seenBy(b, g, "Event")).map((o) => fields<Fields["Event"]>(o)).find((f) => f.title === "Mum");
    // One day: from its midnight UTC to the midnight after it.
    expect(mum).toEqual({ title: "Mum", starts: Date.UTC(2026, 11, 21), ends: Date.UTC(2026, 11, 22), all_day: true, location: "", yearly: true });
    // Several days: it ends at the midnight after its last day; the form reads it back as the days it was given.
    fill(form(), { Title: "Skiing", Starts: "2026-12-27", Ends: "2026-12-30" });
    fireEvent.click(form().getByRole("button", { name: "Add the event" }));
    await waitFor(() => expect(calendar().at(-1)).toEqual(["2026-12-27", "Skiing"]));
    await settled();
    const skiing = (await ofType(a, g, "Event")).find((o) => fields<Fields["Event"]>(o).title === "Skiing")!;
    expect(fields<Fields["Event"]>(skiing)).toMatchObject({ starts: Date.UTC(2026, 11, 27), ends: Date.UTC(2026, 11, 31), all_day: true });
    expect(entry("Skiing").getByText(/^All day, until .*30/)).toBeDefined();
    fireEvent.click(entry("Skiing").getByRole("button", { name: "Edit Skiing" }));
    const days = within(screen.getByRole("form", { name: "Edit Skiing" }));
    expect([days.getByLabelText("Starts"), days.getByLabelText("Ends")].map((i) => (i as HTMLInputElement).value)).toEqual(["2026-12-27", "2026-12-30"]);
    fireEvent.click(days.getByRole("button", { name: "Cancel" }));

    // A delete, and what the other device planned meanwhile.
    fireEvent.click(entry("Market").getByRole("button", { name: "Delete Market" }));
    await waitFor(() => expect(calendar().flat()).not.toContain("Market"));
    await settled();
    await b.core.createObject(g, undefined, body("Event", { title: "New Year", starts: Date.UTC(2027, 0, 1), ends: Date.UTC(2027, 0, 2), all_day: true, location: "", yearly: true }));
    await b.core.sync();
    focus();
    // It is next month's: the month is in the path, and the months beside it one step away.
    await waitFor(() => expect(calendar().flat()).not.toContain("Market"));
    expect(calendar().flat()).not.toContain("New Year");
    fireEvent.click(within(screen.getByRole("navigation", { name: "Month" })).getByRole("link", { name: "Later" }));
    expect(window.location.pathname).toBe(`/g/${g}/calendar/2027-01`);
    await waitFor(() => expect(calendar()).toEqual([["2027-01-01", "New Year"]]));
    fireEvent.click(within(screen.getByRole("navigation", { name: "Month" })).getByRole("link", { name: "Earlier" }));
    expect(window.location.pathname).toBe(`/g/${g}/calendar/2026-12`);
    await waitFor(() => expect(calendar().at(-1)).toEqual(["2026-12-27", "Skiing"]));
    expect((await ofType(b, g, "Event")).map((o) => fields<Fields["Event"]>(o).title).sort()).toEqual(["Christmas dinner", "Concert", "Drinks", "Mum", "New Year", "Skiing"]);
    done();
  });

  it("F82 polls: a choice poll and a dates poll; voting shows one's own answer; voting again changes it and adds none", async () => {
    const { a, b, g, A, B, done } = await pair("Polls");
    open(a, `/g/${g}/polls`);
    await screen.findByText("No polls yet.");
    const form = () => within(screen.getByRole("form", { name: "A new poll" }));
    const poll = (question: string) => within(screen.getByRole("article", { name: question }));
    const votes = async (by: Browser, of: string) => (await ofType(by, g, "Vote")).filter((v) => v.parent_id === of);
    const answers = async (by: Browser, of: string, user: string) => fields<Fields["Vote"]>((await votes(by, of)).find((v) => v.author === user)).answers;

    // A choice poll, from the form.
    fireEvent.change(form().getByLabelText("Question"), { target: { value: "Where?" } });
    fireEvent.change(form().getByLabelText("Option 1"), { target: { value: "Pub" } });
    fireEvent.change(form().getByLabelText("Option 2"), { target: { value: "Club" } });
    fireEvent.click(form().getByRole("button", { name: "Another option" }));
    fireEvent.change(form().getByLabelText("Option 3"), { target: { value: "Home" } });
    fireEvent.click(form().getByRole("button", { name: "Start the poll" }));
    await screen.findByRole("article", { name: "Where?" });
    await settled();
    const where = (await ofType(a, g, "Poll"))[0];
    const choice = fields<Fields["Poll"]>(where);
    expect(choice).toMatchObject({ question: "Where?", kind: "Choice", multi: false });
    expect(choice.closes_at).toBeUndefined();
    expect(choice.options.map((o) => [o.text, o.pos])).toEqual([["Pub", 1], ["Club", 2], ["Home", 3]]);
    const [pub, club] = choice.options.map((o) => o.id);
    expect(poll("Where?").getAllByRole("radio").map((r) => [r.closest("label")!.textContent, (r as HTMLInputElement).checked])).toEqual([["Pub", false], ["Club", false], ["Home", false]]);
    expect(poll("Where?").getByRole("status").textContent).toBe("You have not answered yet.");

    // Voting shows one's own answer.
    fireEvent.click(poll("Where?").getByRole("radio", { name: "Pub" }));
    await waitFor(() => expect(poll("Where?").getByRole("status").textContent).toBe("Your answer: Pub"));
    expect(poll("Where?").getByRole("radio", { name: "Pub" })).toHaveProperty("checked", true);
    await settled();
    expect(await answers(a, where.id, A)).toEqual([{ option_id: pub, answer: "Yes" }]);

    // Voting again changes it and adds none: one vote per person per poll.
    fireEvent.click(poll("Where?").getByRole("radio", { name: "Club" }));
    await waitFor(() => expect(poll("Where?").getByRole("status").textContent).toBe("Your answer: Club"));
    expect(poll("Where?").getAllByRole("radio").map((r) => (r as HTMLInputElement).checked)).toEqual([false, true, false]);
    await settled();
    expect(await votes(a, where.id)).toHaveLength(1);
    expect(await answers(a, where.id, A)).toEqual([{ option_id: club, answer: "Yes" }]);
    await b.core.sync();
    expect(await votes(b, where.id)).toHaveLength(1);
    expect(await answers(b, where.id, A)).toEqual([{ option_id: club, answer: "Yes" }]);

    // Another member's vote is theirs: one's own answer stays one's own, and how they add up is the core's tally (F73).
    await b.core.createObject(g, where.id, body("Vote", { answers: [{ option_id: pub, answer: "Yes" }] }));
    await b.core.sync();
    focus();
    await waitFor(async () => expect(await votes(a, where.id)).toHaveLength(2));
    await settled();
    expect(poll("Where?").getByRole("status").textContent).toBe("Your answer: Club");
    expect(poll("Where?").getAllByRole("radio").map((r) => (r as HTMLInputElement).checked)).toEqual([false, true, false]);
    await waitFor(() => expect(poll("Where?").getByText("2 answered")).toBeDefined());

    // Who started the poll rewords an option: the same option, so the votes on it stand.
    fireEvent.click(poll("Where?").getByRole("button", { name: "Edit the options" }));
    const options = within(screen.getByRole("form", { name: "The options of Where?" }));
    expect(options.getByLabelText("Option 1")).toHaveProperty("value", "Pub");
    fireEvent.change(options.getByLabelText("Option 1"), { target: { value: "The Pub" } });
    fireEvent.click(options.getByRole("button", { name: "Save the options" }));
    await waitFor(() => expect(poll("Where?").getAllByRole("radio").map((r) => r.closest("label")!.textContent)).toEqual(["The Pub", "Club", "Home"]));
    await settled();
    expect(fields<Fields["Poll"]>(await a.core.readObject(g, where.id)).options.map((o) => [o.id, o.text])).toEqual([[pub, "The Pub"], [club, "Club"], [choice.options[2].id, "Home"]]);
    expect(await votes(a, where.id)).toHaveLength(2);
    expect(poll("Where?").getByText("2 answered")).toBeDefined();

    // A dates poll: a yes, maybe or no on each date.
    fireEvent.change(form().getByLabelText("Kind"), { target: { value: "Dates" } });
    fireEvent.change(form().getByLabelText("Question"), { target: { value: "When?" } });
    fireEvent.change(form().getByLabelText("Date 1"), { target: { value: "2026-12-30T19:00" } });
    fireEvent.change(form().getByLabelText("Date 2"), { target: { value: "2026-12-31T19:00" } });
    fireEvent.change(form().getByLabelText("Closes (optional)"), { target: { value: "2099-01-01T00:00" } });
    fireEvent.click(form().getByRole("button", { name: "Start the poll" }));
    await screen.findByRole("article", { name: "When?" });
    await settled();
    const when = (await ofType(a, g, "Poll")).find((p) => fields<Fields["Poll"]>(p).kind === "Dates")!;
    const dates = fields<Fields["Poll"]>(when);
    expect(dates).toMatchObject({ question: "When?", multi: true, closes_at: new Date("2099-01-01T00:00").getTime() });
    expect(dates.options.map((o) => [o.text, o.slot, o.pos])).toEqual([["", new Date("2026-12-30T19:00").getTime(), 1], ["", new Date("2026-12-31T19:00").getTime(), 2]]);
    const [d1, d2] = dates.options.map((o) => o.id);
    // Newest first.
    expect(screen.getAllByRole("article").map((p) => p.getAttribute("aria-label"))).toEqual(["When?", "Where?"]);
    const slots = () => poll("When?").getAllByRole("group").map((slot) => within(slot));
    expect(slots()).toHaveLength(2);
    expect(slots()[0].getAllByRole("radio").map((r) => r.closest("label")!.textContent)).toEqual(["Yes", "Maybe", "No"]);
    fireEvent.click(slots()[0].getByRole("radio", { name: "Yes" }));
    await waitFor(() => expect(slots()[0].getByRole("radio", { name: "Yes" })).toHaveProperty("checked", true));
    await settled();
    fireEvent.click(slots()[1].getByRole("radio", { name: "Maybe" }));
    await waitFor(() => expect(slots()[1].getByRole("radio", { name: "Maybe" })).toHaveProperty("checked", true));
    await settled();
    expect(await answers(a, when.id, A)).toEqual([{ option_id: d1, answer: "Yes" }, { option_id: d2, answer: "Maybe" }]);
    fireEvent.click(slots()[0].getByRole("radio", { name: "No" }));
    await waitFor(() => expect(slots()[0].getByRole("radio", { name: "No" })).toHaveProperty("checked", true));
    expect(slots()[0].getByRole("radio", { name: "Yes" })).toHaveProperty("checked", false);
    await settled();
    expect(await votes(a, when.id)).toHaveLength(1);
    await b.core.sync();
    expect((await answers(b, when.id, A)).sort((x, y) => (x.option_id === d1 ? -1 : y.option_id === d1 ? 1 : 0))).toEqual([{ option_id: d1, answer: "No" }, { option_id: d2, answer: "Maybe" }]);
    // The choice poll's vote is untouched by all of this.
    expect(await answers(b, where.id, A)).toEqual([{ option_id: club, answer: "Yes" }]);

    // Several answers where the poll allows them; taking one's answer back leaves none.
    fireEvent.change(form().getByLabelText("Kind"), { target: { value: "Choice" } });
    fireEvent.change(form().getByLabelText("Question"), { target: { value: "What to bring?" } });
    fireEvent.change(form().getByLabelText("Option 1"), { target: { value: "Wine" } });
    fireEvent.change(form().getByLabelText("Option 2"), { target: { value: "Cheese" } });
    fireEvent.click(form().getByLabelText("Several answers allowed"));
    fireEvent.click(form().getByRole("button", { name: "Start the poll" }));
    await screen.findByRole("article", { name: "What to bring?" });
    await settled();
    const bring = (await ofType(a, g, "Poll")).find((p) => fields<Fields["Poll"]>(p).question === "What to bring?")!;
    expect(fields<Fields["Poll"]>(bring).multi).toBe(true);
    fireEvent.click(poll("What to bring?").getByRole("checkbox", { name: "Wine" }));
    await waitFor(() => expect(poll("What to bring?").getByRole("status").textContent).toBe("Your answer: Wine"));
    await settled();
    fireEvent.click(poll("What to bring?").getByRole("checkbox", { name: "Cheese" }));
    await waitFor(() => expect(poll("What to bring?").getByRole("status").textContent).toBe("Your answer: Wine, Cheese"));
    await settled();
    fireEvent.click(poll("What to bring?").getByRole("checkbox", { name: "Wine" }));
    await waitFor(() => expect(poll("What to bring?").getByRole("status").textContent).toBe("Your answer: Cheese"));
    await settled();
    expect(await votes(a, bring.id)).toHaveLength(1);
    fireEvent.click(poll("What to bring?").getByRole("button", { name: "Take my answer back" }));
    await waitFor(() => expect(poll("What to bring?").getByRole("status").textContent).toBe("You have not answered yet."));
    await settled();
    expect(await votes(a, bring.id)).toEqual([]);

    // Another member's poll is voted on like one's own, and is theirs to delete.
    const theirs = await b.core.createObject(g, undefined, body("Poll", { question: "Bob asks", kind: "Choice", options: [{ id: crypto.randomUUID(), text: "Fine", pos: 1 }], multi: false }));
    await b.core.sync();
    focus();
    await screen.findByRole("article", { name: "Bob asks" });
    expect(poll("Bob asks").queryByRole("button", { name: "Delete" })).toBeNull();
    expect(poll("Where?").getByRole("button", { name: "Delete" })).toBeDefined();
    fireEvent.click(poll("Bob asks").getByRole("radio", { name: "Fine" }));
    await waitFor(() => expect(poll("Bob asks").getByRole("status").textContent).toBe("Your answer: Fine"));
    await settled();
    await b.core.sync();
    expect((await votes(b, theirs)).map((v) => v.author)).toEqual([A]);
    expect((await votes(b, where.id)).map((v) => v.author).sort()).toEqual([A, B].sort());
    done();
  });

  it("F83 money: the pools with the general pool first; an expense in each split; a settlement; an edit of a settlement is not offered", async () => {
    const { a, b, g, A, B, done } = await pair("Money");
    // A pool made before the general one was ever written: the general pool still comes first.
    const ski = await a.core.createObject(g, undefined, body("ExpensePool", { title: "Ski trip", archived: false }));
    await syncAll(a, b);
    const general = a.core.generalPoolId(g);

    open(a, `/g/${g}/money`);
    await screen.findByRole("link", { name: "Ski trip" });
    const pools = () => within(section().getByRole("list")).getAllByRole("link").map((l) => [l.textContent, l.getAttribute("href")]);
    expect(pools()).toEqual([["General", `/g/${g}/money/${general}`], ["Ski trip", `/g/${g}/money/${ski}`]]);
    expect(await a.core.readObject(g, general)).toBeUndefined();
    fireEvent.change(screen.getByRole("textbox", { name: "A new pool's title" }), { target: { value: "Dinners" } });
    fireEvent.click(screen.getByRole("button", { name: "Create" }));
    await waitFor(() => expect(pools().map((p) => p[0])).toEqual(["General", "Ski trip", "Dinners"]));
    await settled();

    // The general pool at its own path, empty; an expense split equally writes the pool with it.
    fireEvent.click(screen.getByRole("link", { name: "General" }));
    expect(window.location.pathname).toBe(`/g/${g}/money/${general}`);
    expect(screen.getByRole("heading", { name: "General", level: 3 })).toBeDefined();
    expect(screen.getByText("No expenses in this pool yet.")).toBeDefined();
    const form = (name: string) => within(screen.getByRole("form", { name }));
    const fill = (f: ReturnType<typeof within>, values: Record<string, string>) => {
      for (const [label, value] of Object.entries(values)) fireEvent.change(f.getByLabelText(label), { target: { value } });
    };
    const expenses = () => within(screen.getByRole("list", { name: "Expenses" }));
    const expense = (what: string) => within(expenses().getByText(what, { selector: "strong" }).closest("li") as HTMLElement);
    const stored = async (by: Browser, what: string) => fields<Fields["Expense"]>((await ofType(by, g, "Expense")).find((e) => fields<Fields["Expense"]>(e).description === what));
    const day = Date.UTC(2026, 10, 1);

    const add = form("A new expense");
    expect(add.getByLabelText("Paid by")).toHaveProperty("value", A);
    expect(add.getByLabelText("Currency")).toHaveProperty("value", "EUR");
    expect(within(add.getByRole("group", { name: "Who takes part" })).getAllByRole("checkbox").map((c) => [c.closest("label")!.textContent, (c as HTMLInputElement).checked])).toEqual([["Anna", true], ["Bob", true]]);
    fill(add, { "What for": "dinner", Amount: "30", Date: "2026-11-01" });
    fireEvent.click(add.getByRole("button", { name: "Add the expense" }));
    await waitFor(() => expect(expense("dinner").getByText(formatAmount(3000, "EUR"))).toBeDefined());
    expect(expense("dinner").getByText(/ · paid by Anna · split equally: Anna, Bob$/)).toBeDefined();
    await settled();
    expect(await a.core.readObject(g, general)).toMatchObject({ id: general, author: A, body: { type: "ExpensePool", fields: { title: "General", archived: false } } });
    expect(await stored(a, "dinner")).toEqual({ amount: 3000, currency: "EUR", paid_by: A, participants: [{ user_id: A, share: 0 }, { user_id: B, share: 0 }], split: "Equal", kind: "Expense", description: "dinner", date: day });
    expect((await ofType(a, g, "Expense")).map((e) => e.parent_id)).toEqual([general]);

    // By weight: each one's weight beside their name.
    fill(form("A new expense"), { "What for": "taxi", Amount: "12,00", Date: "2026-11-02", Split: "Weights" });
    fill(form("A new expense"), { "Weight of Anna": "1", "Weight of Bob": "2" });
    fireEvent.click(form("A new expense").getByRole("button", { name: "Add the expense" }));
    await waitFor(() => expect(expense("taxi").getByText(/ · by weight: Anna 1, Bob 2$/)).toBeDefined());
    await settled();
    expect(await stored(a, "taxi")).toMatchObject({ amount: 1200, split: "Weights", participants: [{ user_id: A, share: 1 }, { user_id: B, share: 2 }], date: day + 86_400_000 });

    // Exact amounts: the core takes them when they add up to the amount, and says so when they do not.
    fill(form("A new expense"), { "What for": "tickets", Amount: "30.00", Split: "Exact" });
    fill(form("A new expense"), { "Share of Anna": "10", "Share of Bob": "10" });
    fireEvent.click(form("A new expense").getByRole("button", { name: "Add the expense" }));
    await screen.findByText("the exact shares do not sum to the amount");
    expect(await ofType(a, g, "Expense")).toHaveLength(2);
    expect(expenses().queryByText("tickets")).toBeNull();
    await waitFor(() => expect(form("A new expense").getByRole("button", { name: "Add the expense" })).toHaveProperty("disabled", false));
    fill(form("A new expense"), { "Share of Bob": "20.00" });
    fireEvent.click(form("A new expense").getByRole("button", { name: "Add the expense" }));
    await waitFor(() => expect(expense("tickets").getByText(new RegExp(` · Anna ${formatAmount(1000, "EUR").replace(/[.$]/g, "\\$&")}, Bob ${formatAmount(2000, "EUR").replace(/[.$]/g, "\\$&")}$`))).toBeDefined());
    expect(screen.queryByText("the exact shares do not sum to the amount")).toBeNull();
    await settled();
    expect(await stored(a, "tickets")).toMatchObject({ amount: 3000, split: "Exact", participants: [{ user_id: A, share: 1000 }, { user_id: B, share: 2000 }] });
    // Newest day first. What it all comes to is the core's, shown under them (F72).
    expect(expenses().getAllByRole("listitem").map((li) => li.querySelector("strong")!.textContent)).toEqual(["tickets", "taxi", "dinner"]);
    await screen.findByRole("region", { name: "Balances" });

    // A settlement: written down, taken back, never edited.
    expect(screen.queryByRole("list", { name: "Settlements" })).toBeNull();
    const settle = form("A settlement");
    fireEvent.click(settle.getByRole("button", { name: "Write the settlement down" }));
    expect(screen.getByRole("alert").textContent).toBe("Choose who was paid.");
    fill(settle, { "Who paid": B, "Who was paid": A, "Amount paid": "15", "Paid on": "2026-11-03" });
    fireEvent.click(settle.getByRole("button", { name: "Write the settlement down" }));
    const settlements = within(await screen.findByRole("list", { name: "Settlements" }));
    const row = within(settlements.getByText("Bob paid Anna").closest("li") as HTMLElement);
    expect(row.getByText(formatAmount(1500, "EUR"))).toBeDefined();
    await settled();
    expect((await ofType(a, g, "Settlement")).map((o) => [o.parent_id, o.author, o.body.fields])).toEqual([[general, A, { from: B, to: A, amount: 1500, currency: "EUR", date: day + 2 * 86_400_000 }]]);
    expect(row.queryByRole("button", { name: /Edit/ })).toBeNull();
    expect(row.getAllByRole("button").map((x) => x.textContent)).toEqual(["Take back"]);
    // An expense is edited in the form it was made in.
    expect(expense("dinner").getByRole("button", { name: "Edit dinner" })).toBeDefined();
    fireEvent.click(expense("dinner").getByRole("button", { name: "Edit dinner" }));
    const edit = form("Edit dinner");
    expect(edit.getByLabelText("Amount")).toHaveProperty("value", "30.00");
    expect(edit.getByLabelText("Date")).toHaveProperty("value", "2026-11-01");
    fill(edit, { Amount: "36" });
    fireEvent.click(edit.getByRole("button", { name: "Save the expense" }));
    await waitFor(() => expect(expense("dinner").getByText(formatAmount(3600, "EUR"))).toBeDefined());
    expect(screen.queryByRole("form", { name: "Edit dinner" })).toBeNull();
    await settled();

    // The other device has all of it; the pools still start with the general one.
    await b.core.sync();
    expect((await ofType(b, g, "Expense")).map((e) => fields<Fields["Expense"]>(e)).map((f) => [f.description, f.amount, f.split]).sort()).toEqual([["dinner", 3600, "Equal"], ["taxi", 1200, "Weights"], ["tickets", 3000, "Exact"]]);
    expect(await ofType(b, g, "Settlement")).toHaveLength(1);
    expect((await ofType(b, g, "ExpensePool")).map((p) => fields<Fields["ExpensePool"]>(p).title).sort()).toEqual(["Dinners", "General", "Ski trip"]);
    fireEvent.click(row.getByRole("button", { name: "Take back that Bob paid Anna" }));
    await waitFor(() => expect(screen.queryByRole("list", { name: "Settlements" })).toBeNull());
    await settled();
    expect(await seenBy(b, g, "Settlement")).toEqual([]);
    fireEvent.click(section().getByRole("link", { name: "Pools" }));
    expect(pools().map((p) => p[0])).toEqual(["General", "Ski trip", "Dinners"]);
    done();
  });

  it("F83 money, tickets: a ticket expense with a share and a file for each person", async () => {
    const { a, b, g, A, B, done } = await pair("Tickets");
    const general = a.core.generalPoolId(g);
    open(a, `/g/${g}/money/${general}`);
    await screen.findByText("No expenses in this pool yet.");
    const add = within(screen.getByRole("form", { name: "A new expense" }));
    fireEvent.change(add.getByLabelText("What for"), { target: { value: "concert" } });
    fireEvent.change(add.getByLabelText("Amount"), { target: { value: "90" } });
    fireEvent.click(add.getByLabelText("Tickets, one for each who takes part"));
    // Tickets split equally: the split is not a choice.
    expect(add.getByLabelText("Split")).toHaveProperty("disabled", true);
    expect(add.getByLabelText("Split")).toHaveProperty("value", "Equal");
    // Only Anna takes part for now.
    fireEvent.click(within(add.getByRole("group", { name: "Who takes part" })).getByRole("checkbox", { name: "Bob" }));
    fireEvent.click(add.getByRole("button", { name: "Add the expense" }));
    await screen.findByText("No ticket handed out yet.");
    await settled();
    const concert = (await ofType(a, g, "Expense"))[0];
    expect(fields<Fields["Expense"]>(concert)).toMatchObject({ kind: "Ticket", split: "Equal", amount: 9000, participants: [{ user_id: A, share: 0 }] });
    expect(screen.getByText(/ · tickets for Anna$/)).toBeDefined();

    // A ticket for Anna, with its file: encrypted and uploaded by the core into the share's slot.
    const hand = () => within(screen.getByRole("form", { name: "Hand out a ticket of concert" }));
    const pdf = Uint8Array.from([0x25, 0x50, 0x44, 0x46, ...Array.from({ length: 300 }, (_, i) => (i * 13) % 256)]);
    expect(hand().getByRole("button", { name: "Hand out" })).toHaveProperty("disabled", true);
    fireEvent.change(hand().getByRole("combobox", { name: "Who gets the ticket" }), { target: { value: A } });
    fireEvent.change(hand().getByLabelText("The ticket's file"), { target: { files: [new File([pdf], "ticket.pdf", { type: "application/pdf" })] } });
    fireEvent.click(hand().getByRole("button", { name: "Hand out" }));
    const tickets = () => within(screen.getByRole("list", { name: "Tickets of concert" }));
    await waitFor(() => expect(tickets().getAllByRole("listitem").map((li) => li.querySelector("strong")!.textContent)).toEqual(["Anna"]));
    await settled();
    const share = (await ofType(a, g, "TicketShare"))[0];
    const held = fields<Fields["TicketShare"]>(share);
    expect(share.parent_id).toBe(concert.id);
    expect(held).toMatchObject({ holder_user_id: A, holder_name: "", status: "Held", file: { slot: "file", name: "ticket.pdf", media_type: "application/pdf" } });
    expect(world.server.hasBlob(`g/${g}/o/${share.id}/file`)).toBe(true);
    await b.core.sync();
    expect(await b.core.downloadFile(g, share.id, fields<Fields["TicketShare"]>(await b.core.readObject(g, share.id)).file!)).toEqual(pdf);

    // The file comes back through the core when it is asked for.
    const shown: Blob[] = [];
    URL.createObjectURL = (blob: Blob) => `blob:test/${shown.push(blob)}`;
    URL.revokeObjectURL = () => {};
    fireEvent.click(tickets().getByRole("button", { name: "Fetch the ticket of Anna" }));
    const link = await tickets().findByRole("link", { name: "Open the ticket of Anna (ticket.pdf)" });
    expect(link.getAttribute("href")).toBe("blob:test/1");
    expect(shown[0].type).toBe("application/pdf");
    expect(new Uint8Array(await shown[0].arrayBuffer())).toEqual(pdf);

    // Where it stands, and a transfer: the holder changes and, on the expense, the one who takes part.
    fireEvent.change(tickets().getByRole("combobox", { name: "Where the ticket of Anna stands" }), { target: { value: "Offered" } });
    await waitFor(async () => expect(fields<Fields["TicketShare"]>(await a.core.readObject(g, share.id)).status).toBe("Offered"));
    await settled();
    fireEvent.change(tickets().getByRole("combobox", { name: "Holder of the ticket of Anna" }), { target: { value: B } });
    await waitFor(() => expect(tickets().getAllByRole("listitem").map((li) => li.querySelector("strong")!.textContent)).toEqual(["Bob"]));
    await settled();
    await b.core.sync();
    expect(fields<Fields["TicketShare"]>(await b.core.readObject(g, share.id))).toEqual({ ...held, holder_user_id: B, status: "Offered" });
    expect(fields<Fields["Expense"]>(await b.core.readObject(g, concert.id)).participants).toEqual([{ user_id: B, share: 0 }]);
    expect(screen.getByText(/ · tickets for Bob$/)).toBeDefined();
    fireEvent.change(tickets().getByRole("combobox", { name: "Where the ticket of Bob stands" }), { target: { value: "Used" } });
    await waitFor(async () => expect(fields<Fields["TicketShare"]>(await a.core.readObject(g, share.id)).status).toBe("Used"));
    await settled();

    // Someone who is not in the app holds by name; the file can follow later.
    fireEvent.change(hand().getByRole("combobox", { name: "Who gets the ticket" }), { target: { value: "guest" } });
    fireEvent.change(hand().getByRole("textbox", { name: "Their name" }), { target: { value: "Bob's cousin" } });
    fireEvent.click(hand().getByRole("button", { name: "Hand out" }));
    await waitFor(() => expect(tickets().getAllByRole("listitem").map((li) => li.querySelector("strong")!.textContent)).toEqual(["Bob", "Bob's cousin"]));
    await settled();
    const cousin = (await ofType(a, g, "TicketShare")).find((s) => s.id !== share.id)!;
    expect(fields<Fields["TicketShare"]>(cousin)).toEqual({ holder_name: "Bob's cousin", status: "Held" });
    expect(within(tickets().getByText("Bob's cousin", { selector: "strong" }).closest("li") as HTMLElement).getByText("no file yet")).toBeDefined();
    const png = new File([PNG], "ticket.png", { type: "image/png" });
    fireEvent.change(tickets().getByLabelText("The file of the ticket of Bob's cousin"), { target: { files: [png] } });
    await tickets().findByRole("button", { name: "Fetch the ticket of Bob's cousin" });
    await settled();
    await b.core.sync();
    const theirs = fields<Fields["TicketShare"]>(await b.core.readObject(g, cousin.id));
    expect(theirs).toMatchObject({ holder_name: "Bob's cousin", status: "Held", file: { slot: "file" } });
    expect(await b.core.downloadFile(g, cousin.id, theirs.file!)).toEqual(PNG);

    // A ticket taken back is gone, and its file with it; the expense deleted takes the rest.
    fireEvent.click(tickets().getByRole("button", { name: "Take back the ticket of Bob's cousin" }));
    await waitFor(() => expect(tickets().getAllByRole("listitem")).toHaveLength(1));
    await settled();
    expect(world.server.hasBlob(`g/${g}/o/${cousin.id}/file`)).toBe(false);
    fireEvent.click(screen.getByRole("button", { name: "Delete concert" }));
    await screen.findByText("No expenses in this pool yet.");
    await settled();
    expect(await seenBy(b, g, "TicketShare")).toEqual([]);
    expect(world.server.hasBlob(`g/${g}/o/${share.id}/file`)).toBe(false);
    done();
  });

  it("F84 map, the list: the group's recommendations (venues) by category; adding one shows it; a comment and a reaction under it", async () => {
    const { a, b, g, done } = await pair("Places");
    const venue = (name: string, category: Fields["Venue"]["category"], more: Partial<Fields["Venue"]> = {}) => a.core.createObject(g, undefined, body("Venue", { name, category, address: "", url: "", notes: "", ...more }));
    const crown = await venue("The Crown", "Pub", { address: "1 High Street", geo: { lat: 52.37, lng: 4.9 }, url: "javascript:alert(1)" });
    await venue("Zest", "Restaurant");
    await venue("Alibi", "Bar");
    await venue("Anchor", "Pub");
    await syncAll(a, b);

    open(a, `/g/${g}/places`);
    await screen.findByRole("article", { name: "The Crown" });
    /** The list as it reads: each category with the venues under it. */
    const places = () => [...document.querySelectorAll("section.day")].map((c) => [c.querySelector("h4")!.textContent, ...[...c.querySelectorAll("article")].map((v) => v.getAttribute("aria-label"))]);
    // The section is the Map; what it has until its tiles is the list, headed Recommendations.
    expect(screen.getByRole("heading", { name: "Map", level: 2 })).toBeDefined();
    expect(screen.getByRole("heading", { name: "Recommendations", level: 3 })).toBeDefined();
    expect(places()).toEqual([
      ["Bars", "Alibi"],
      ["Pubs", "Anchor", "The Crown"],
      ["Restaurants", "Zest"],
    ]);
    const place = (name: string) => within(screen.getByRole("article", { name }));
    expect(place("The Crown").getByText("1 High Street")).toBeDefined();
    // A link that is no web address is text, not something to follow.
    expect(place("The Crown").getByText("javascript:alert(1)").closest("a")).toBeNull();

    // Adding one shows it, under its category.
    const form = within(screen.getByRole("form", { name: "A new place" }));
    fireEvent.click(form.getByRole("button", { name: "Add the place" }));
    expect(screen.getByRole("alert").textContent).toBe("The place needs a name.");
    for (const [label, value] of Object.entries({ Name: "Paradiso", Category: "Club", Address: "Weteringschans 6", Link: "https://paradiso.example/agenda", Notes: "loud on Fridays" })) fireEvent.change(form.getByLabelText(label), { target: { value } });
    fireEvent.click(form.getByRole("button", { name: "Add the place" }));
    await waitFor(() =>
      expect(places()).toEqual([
        ["Bars", "Alibi"],
        ["Pubs", "Anchor", "The Crown"],
        ["Clubs", "Paradiso"],
        ["Restaurants", "Zest"],
      ]),
    );
    await settled();
    expect(form.getByLabelText("Name")).toHaveProperty("value", "");
    const link = place("Paradiso").getByRole("link", { name: "https://paradiso.example/agenda" });
    expect([link.getAttribute("href"), link.getAttribute("rel")]).toEqual(["https://paradiso.example/agenda", "noopener noreferrer"]);
    expect(place("Paradiso").getByText("loud on Fridays")).toBeDefined();
    expect(place("Paradiso").getByText(/^Anna · /)).toBeDefined();
    const paradiso = (await seenBy(b, g, "Venue")).find((v) => fields<Fields["Venue"]>(v).name === "Paradiso")!;
    expect(fields<Fields["Venue"]>(paradiso)).toEqual({ name: "Paradiso", category: "Club", address: "Weteringschans 6", url: "https://paradiso.example/agenda", notes: "loud on Fridays" });

    // A comment and a reaction under it, one's own and the other member's.
    fireEvent.change(place("Paradiso").getByRole("textbox", { name: "Write a comment" }), { target: { value: "great sound" } });
    fireEvent.click(place("Paradiso").getByRole("button", { name: "Comment" }));
    await place("Paradiso").findByText("great sound");
    await settled();
    fireEvent.click(place("Paradiso").getByRole("button", { name: "React with 🎉" }));
    await waitFor(() => expect(within(place("Paradiso").getByRole("list", { name: "Reactions" })).getAllByRole("listitem").map((li) => li.textContent)).toEqual(["🎉 Anna"]));
    await settled();
    await b.core.sync();
    await b.core.createObject(g, paradiso.id, body("Comment", { text: "too loud" }));
    await b.core.createObject(g, paradiso.id, body("Reaction", { emoji: "😮" }));
    await b.core.sync();
    focus();
    await place("Paradiso").findByText("too loud");
    expect(within(place("Paradiso").getByRole("list", { name: "Comments" })).getAllByRole("listitem").map((li) => li.querySelector("p.text")!.textContent)).toEqual(["great sound", "too loud"]);
    expect(within(place("Paradiso").getByRole("list", { name: "Reactions" })).getAllByRole("listitem").map((li) => li.textContent).sort()).toEqual(["🎉 Anna", "😮 Bob"].sort());
    expect(place("Alibi").queryByRole("list", { name: "Comments" })).toBeNull();
    expect((await ofType(b, g, "Comment")).map((c) => c.parent_id)).toEqual([paradiso.id, paradiso.id]);

    // An edit moves it to its new category and keeps the position the form does not show.
    await settled();
    fireEvent.click(place("The Crown").getByRole("button", { name: "Edit The Crown" }));
    const edit = within(screen.getByRole("form", { name: "Edit The Crown" }));
    expect(edit.getByLabelText("Category")).toHaveProperty("value", "Pub");
    fireEvent.change(edit.getByLabelText("Category"), { target: { value: "Bar" } });
    fireEvent.change(edit.getByLabelText("Link"), { target: { value: "" } });
    fireEvent.click(edit.getByRole("button", { name: "Save the place" }));
    await waitFor(() => expect(places().slice(0, 2)).toEqual([["Bars", "Alibi", "The Crown"], ["Pubs", "Anchor"]]));
    await settled();
    await b.core.sync();
    expect(fields<Fields["Venue"]>(await b.core.readObject(g, crown))).toEqual({ name: "The Crown", category: "Bar", address: "1 High Street", geo: { lat: 52.37, lng: 4.9 }, url: "", notes: "" });

    // A place's position is typed, both numbers or neither, with a point or a comma; there is no map to pick it on.
    fireEvent.click(place("Anchor").getByRole("button", { name: "Edit Anchor" }));
    const position = within(screen.getByRole("form", { name: "Edit Anchor" }));
    fireEvent.change(position.getByLabelText("Latitude"), { target: { value: "52.3623" } });
    fireEvent.click(position.getByRole("button", { name: "Save the place" }));
    expect(screen.getByRole("alert").textContent).toBe("A position is a latitude and a longitude: give both, or neither.");
    fireEvent.change(position.getByLabelText("Longitude"), { target: { value: "4,8838" } });
    fireEvent.click(position.getByRole("button", { name: "Save the place" }));
    await place("Anchor").findByText("52.3623, 4.8838");
    await settled();
    await b.core.sync();
    expect(fields<Fields["Venue"]>((await ofType(b, g, "Venue")).find((v) => fields<Fields["Venue"]>(v).name === "Anchor")).geo).toEqual({ lat: 52.3623, lng: 4.8838 });

    // The list is all there is: no map, and nothing of a third party's on the page.
    expect(document.querySelector("iframe, canvas, script, link[rel='stylesheet'], img")).toBeNull();
    expect([...document.querySelectorAll("section.section a[href]")].map((l) => l.getAttribute("href")).filter((h) => !h!.startsWith("/"))).toEqual(["https://paradiso.example/agenda"]);

    // A place deleted takes what is under it along.
    fireEvent.click(place("Paradiso").getByRole("button", { name: "Delete Paradiso" }));
    await waitFor(() => expect(places().map((c) => c[0])).toEqual(["Bars", "Pubs", "Restaurants"]));
    await settled();
    expect(await seenBy(b, g, "Comment")).toEqual([]);
    expect(await ofType(b, g, "Reaction")).toEqual([]);
    expect((await ofType(b, g, "Venue")).map((v) => fields<Fields["Venue"]>(v).name).sort()).toEqual(["Alibi", "Anchor", "The Crown", "Zest"]);
    done();
  });
});
