import { describe, expect, it } from "vitest";
import type { ObjectView, TimelineEntry, TimelineKind } from "../../core";
import { body, type Fields, type TypeName } from "../../core/objects";
import { leadsTo, sentence } from "./activity";

// The timeline's lines: every kind the core names has its words and the
// place it leads to. The entries here are written out as the core hands
// them over; what they count and fold is the core's.

const G = "00000000-0000-4000-8000-000000000001";

function object<T extends TypeName>(id: string, type: T, fields: Fields[T], parent?: string): ObjectView {
  return { id, parent_id: parent, author: "a", authored_at_ms: 0, edited_at_ms: 0, seq: 1, pending: false, body: body(type, fields) };
}

const held = new Map(
  [
    object("album", "Album", { title: "Summer" }),
    object("photo", "Photo", { width: 1, height: 1, caption: "low tide", thumbnail: [] }, "album"),
    object("list", "TodoList", { title: "Shopping" }),
    object("item", "TodoItem", { text: "milk", done: true, pos: 1 }, "list"),
    object("note", "Note", { title: "Plan" }),
    object("pool", "ExpensePool", { title: "Ski trip", archived: false }),
    object("expense", "Expense", { amount: 3000, currency: "EUR", paid_by: "a", participants: [], split: "Equal", kind: "Expense", description: "dinner", date: 0 }, "pool"),
    object("event", "Event", { title: "Dinner", starts: Date.UTC(2026, 11, 24), ends: Date.UTC(2026, 11, 24), all_day: true, location: "", yearly: false }),
    object("poll", "Poll", { question: "Where?", kind: "Choice", options: [], multi: false }),
    object("venue", "Venue", { name: "The Crown", category: "Pub", address: "", url: "", notes: "" }),
    object("message", "Message", { text: "hello" }),
    object("post", "Post", { text: "the beach" }),
    object("on-post", "Photo", { width: 1, height: 1, caption: "", thumbnail: [] }, "post"),
  ].map((o) => [o.id, o]),
);
const find = (id: string | undefined) => (id === undefined ? undefined : held.get(id));

function entry(kind: TimelineKind, count: number, object_ids: string[], subject_id?: string): TimelineEntry {
  const subject = find(subject_id);
  const titles: Record<string, string> = { album: "Summer", list: "Shopping", note: "Plan", pool: "Ski trip", poll: "Where?", venue: "The Crown", message: "hello", photo: "low tide", event: "Dinner" };
  return { group_id: G, kind, actor: kind === "todo_ticked" ? undefined : "a", at_ms: 0, first_at_ms: 0, count, object_ids, subject_id, subject_type: subject?.body.type ?? "", subject_title: subject_id ? (titles[subject_id] ?? "") : "", edited: false, photo_ids: [], comment_ids: [], reactions: [] };
}

describe("the timeline's lines", () => {
  it("says each kind in words, one thing by its title and several by their number", () => {
    const said = (kind: TimelineKind, count: number, ids: string[], subject?: string) => sentence(entry(kind, count, ids, subject), "Anna", find);
    expect(said("photo_added", 1, ["photo"], "album")).toBe("Anna added a photo to Summer");
    expect(said("photo_added", 12, ["photo"], "album")).toBe("Anna added 12 photos to Summer");
    expect(said("album_created", 1, ["album"])).toBe("Anna made the album Summer");
    expect(said("album_created", 3, ["album"])).toBe("Anna made 3 albums");
    expect(said("album_created", 1, ["not held"])).toBe("Anna made an album");
    expect(said("commented", 1, ["c"], "photo")).toBe("Anna commented on low tide");
    expect(said("commented", 2, ["c"], "venue")).toBe("Anna wrote 2 comments on The Crown");
    expect(said("reacted", 1, ["r"], "on-post")).toBe("Anna reacted to a photo");
    expect(said("list_created", 1, ["list"])).toBe("Anna made the list Shopping");
    expect(said("todo_added", 2, ["item"], "list")).toBe("Anna added 2 items to Shopping");
    expect(said("todo_ticked", 1, ["item"], "list")).toBe("An item was ticked off on Shopping");
    expect(said("todo_ticked", 3, ["item"], "list")).toBe("3 items were ticked off on Shopping");
    expect(said("note_created", 1, ["note"])).toBe("Anna made the note Plan");
    expect(said("note_edited", 4, ["u"], "note")).toBe("Anna edited Plan");
    expect(said("pool_created", 1, ["pool"])).toBe("Anna made the pool Ski trip");
    expect(said("expense_added", 1, ["expense"], "pool")).toMatch(/^Anna added .*30.* for dinner$/);
    expect(said("expense_added", 3, ["expense"], "pool")).toBe("Anna added 3 expenses to Ski trip");
    expect(said("settled", 1, ["s"], "pool")).toBe("Anna wrote down a settlement in Ski trip");
    expect(said("event_created", 1, ["event"])).toBe("Anna planned Dinner");
    expect(said("event_created", 2, ["event"])).toBe("Anna planned 2 events");
    expect(said("poll_started", 1, ["poll"])).toBe("Anna started the poll Where?");
    expect(said("voted", 1, ["v"], "poll")).toBe("Anna voted on Where?");
    expect(said("message_sent", 1, ["message"])).toBe("Anna sent a message");
    expect(said("message_sent", 5, ["message"])).toBe("Anna sent 5 messages");
    expect(said("thread_reply", 2, ["m2"], "message")).toBe("Anna replied 2 times to hello");
    expect(said("venue_added", 1, ["venue"])).toBe("Anna added the place The Crown");
  });

  it("leads each line to what it is about", () => {
    const to = (kind: TimelineKind, count: number, ids: string[], subject?: string) => leadsTo(entry(kind, count, ids, subject), find);
    expect(to("photo_added", 12, ["photo"], "album")).toBe("/photos/album");
    expect(to("album_created", 1, ["album"])).toBe("/photos/album");
    expect(to("album_created", 3, ["album"])).toBe("/photos");
    expect(to("commented", 1, ["c"], "photo")).toBe("/photos/album/photo");
    // A photo under a post has no page of its own: the post is on the timeline.
    expect(to("reacted", 1, ["r"], "on-post")).toBe("");
    expect(to("commented", 1, ["c"], "venue")).toBe("/places");
    expect(to("commented", 1, ["c"], "message")).toBe("/chat");
    expect(to("list_created", 1, ["list"])).toBe("/lists/list");
    expect(to("todo_added", 2, ["item"], "list")).toBe("/lists/list");
    expect(to("todo_ticked", 1, ["item"], "list")).toBe("/lists/list");
    expect(to("note_created", 1, ["note"])).toBe("/notes/note");
    expect(to("note_edited", 1, ["u"], "note")).toBe("/notes/note");
    expect(to("pool_created", 1, ["pool"])).toBe("/money/pool");
    expect(to("expense_added", 1, ["expense"], "pool")).toBe("/money/pool");
    expect(to("settled", 1, ["s"], "pool")).toBe("/money/pool");
    expect(to("event_created", 1, ["event"])).toBe("/calendar/2026-12");
    expect(to("poll_started", 1, ["poll"])).toBe("/polls");
    expect(to("voted", 1, ["v"], "poll")).toBe("/polls");
    expect(to("message_sent", 3, ["message"])).toBe("/chat");
    expect(to("thread_reply", 1, ["m2"], "message")).toBe("/chat");
    expect(to("venue_added", 1, ["venue"])).toBe("/places");
    // What the device does not hold still leads to its section.
    expect(to("todo_added", 1, ["x"], "not held")).toBe("/lists");
    expect(to("expense_added", 1, ["x"], "not held")).toBe("/money");
    expect(to("post", 1, ["post"])).toBe("");
  });
});
