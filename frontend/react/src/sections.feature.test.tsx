// @vitest-environment jsdom
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { body, type Fields } from "./core/objects";
import { addMember, type Browser, fields, newGroup, ofType, syncAll, World } from "./core/testing";
import { focus, indicator, leave, open } from "./screens/testing";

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
    done();
  });
});
