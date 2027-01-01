// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { App, OFFLINE, sessionOf, Shell } from "./App";
import type { ObjectBody } from "./core";
import { body } from "./core/objects";
import { addMember, failure, invite, newGroup, ofType, post, profile, syncAll, tap, World } from "./core/testing";
import { approvalRefusal, Approvals } from "./screens/Approvals";
import { Groups } from "./screens/Groups";
import { SignIn } from "./screens/SignIn";
import { focus, go, indicator, leave, open, PNG, Screen } from "./screens/testing";

// Feature suite, "Screens" (docs/01-deappje/03-testing.md): the React
// screens under jsdom, each over a real client on the wasm ModelServer,
// inside the app's Shell with the app's own sync hook.

let world: World;
beforeAll(async () => {
  world = await World.open(16);
});
afterAll(() => world?.free());
afterEach(leave);

describe("screens", () => {
  it("F60 sign-in shows the one button and, signed in, the groups list", async () => {
    const signedOut = render(
      <Shell signedIn={false} onLink={() => {}}>
        <SignIn remember={false} onRemember={() => {}} returnTo="https://app.example/" joining={false} />
      </Shell>,
    );
    const button = screen.getByRole("link", { name: "Sign in with Basable" });
    expect(button.getAttribute("href")).toBe("/.ory/self-service/login/browser?return_to=https%3A%2F%2Fapp.example%2F");
    expect(signedOut.container.querySelectorAll("a.button, button")).toHaveLength(1);
    expect(screen.queryByRole("link", { name: "Groups" })).toBeNull();
    expect(screen.getByRole("checkbox")).toHaveProperty("checked", false);
    cleanup();

    const { A } = world.users();
    const a = await world.browser(A);
    const g1 = await newGroup(a, "Family");
    const g2 = await newGroup(a, "Friends");
    render(<Screen client={a.client}>{(sync) => <Groups client={a.client} sync={sync} />}</Screen>);
    expect((await screen.findByRole("link", { name: "Family" })).getAttribute("href")).toBe(`/g/${g1}`);
    expect(screen.getByRole("link", { name: "Friends" }).getAttribute("href")).toBe(`/g/${g2}`);
    expect(screen.getByRole("link", { name: "Groups" })).toBeDefined();
    expect(screen.getByRole("link", { name: "Approvals" })).toBeDefined();
    expect(screen.queryByText("Sign in with Basable")).toBeNull();
    a.dispose();
  });

  it("F61 groups: create shows the new group; join by link shows the group without keys and the waiting state", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    render(<Screen client={a.client}>{(sync) => <Groups client={a.client} sync={sync} />}</Screen>);
    await screen.findByText("No groups yet. Create one, or paste an invite link.");
    fireEvent.change(screen.getByPlaceholderText("A new group's name"), { target: { value: "Hiking" } });
    fireEvent.click(screen.getByRole("button", { name: "Create" }));
    await screen.findByRole("link", { name: "Hiking" });
    const groups = await a.core.listGroups();
    expect(groups).toHaveLength(1);
    const g = groups[0].id;
    expect(groups[0].holds_keys).toBe(true);
    expect((await a.core.readObject(g, a.core.groupProfileId(g)))?.body).toEqual(profile("Hiking"));
    expect(screen.getByRole("link", { name: "Hiking" }).getAttribute("href")).toBe(`/g/${g}`);
    await waitFor(() => expect(screen.queryByText("new")).toBeNull());
    expect(screen.getByPlaceholderText("A new group's name")).toHaveProperty("value", "");
    cleanup();

    const link = await invite(a, g);
    render(<Screen client={b.client}>{(sync) => <Groups client={b.client} sync={sync} />}</Screen>);
    await screen.findByText("No groups yet. Create one, or paste an invite link.");
    fireEvent.change(screen.getByPlaceholderText("Paste an invite link to join"), { target: { value: link } });
    fireEvent.click(screen.getByRole("button", { name: "Join" }));
    await screen.findByText("Waiting for a member to approve this browser");
    expect(screen.getByText("no key yet")).toBeDefined();
    expect(screen.getByRole("link", { name: /Waiting for a member/ }).getAttribute("href")).toBe(`/g/${g}`);
    expect((await b.core.listGroups()).find((x) => x.id === g)).toEqual({ id: g, holds_keys: false, phase: "new", role: "member" });
    expect((await a.core.pendingKeyRequests()).filter((r) => r.group_id === g)).toHaveLength(1);
    a.dispose();
    b.dispose();
  });

  it("F62 approvals: a pending request shows the fingerprint and whether the invite vouches for it; approving removes it", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Us");
    const link = await invite(a, g);
    await b.core.join(link);
    render(<Screen client={a.client}>{(sync) => <Approvals client={a.client} sync={sync} />}</Screen>);
    const fingerprint = await b.core.fingerprint();
    const row = (await screen.findByText(fingerprint)).closest("li")!;
    expect(within(row).getByText("web")).toBeDefined();
    expect(within(row).getByText(new RegExp(`device of ${B}`))).toBeDefined();
    expect(within(row).getByText("The invite link vouches for this device.")).toBeDefined();

    fireEvent.click(within(row).getByRole("button", { name: "Approve" }));
    await screen.findByText("No device is waiting for keys.");
    expect(screen.queryByText(fingerprint)).toBeNull();
    expect((await a.core.pendingKeyRequests()).filter((r) => r.group_id === g)).toEqual([]);
    expect((await b.core.sync()).keys_received).toEqual([g]);

    // A device of one's own came through no invite: it is listed with its fingerprint, so the person knows
    // which device asks, and it is approved by its pairing code, not by a tap.
    const a2 = await world.browser(A);
    await a2.core.sync();
    focus();
    const own = (await screen.findByText(await a2.core.fingerprint())).closest("li")!;
    expect(within(own).getByText("No invite vouches for it: paste its pairing code below.")).toBeDefined();
    expect(within(own).getByText(new RegExp(`device of ${A}`))).toBeDefined();
    expect(within(own).queryByRole("button", { name: "Approve" })).toBeNull();
    // What a tap would be told, in words.
    expect(approvalRefusal(await failure(tap(a, (await a.core.pendingKeyRequests())[0])))).toBe(
      "Nothing is shared with that device that its keys could be sealed under. Paste its pairing code below, or send it an invite link.",
    );
    const form = within(screen.getByRole("form", { name: "Approve a device by its pairing code" }));
    fireEvent.change(form.getByLabelText("The device's pairing code"), { target: { value: await a2.core.pairingCode() } });
    fireEvent.click(form.getByRole("button", { name: "Approve the device" }));
    await screen.findByText("No device is waiting for keys.");
    expect((await a2.core.sync()).keys_received).toEqual([g]);
    a.dispose();
    b.dispose();
    a2.dispose();
  });

  it("F63 timeline: posts newest first; compose adds one; edit and delete on own posts only", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Us");
    await addMember(a, b, g);
    const first = await post(a, g, "first, by A");
    await syncAll(a, b);
    await post(b, g, "second, by B");
    await syncAll(b, a);

    open(a, `/g/${g}`);
    await screen.findByRole("heading", { name: "Us" });
    expect(screen.getByRole("heading", { name: "Timeline" })).toBeDefined();
    const texts = () => [...document.querySelectorAll("ul.posts > li")].map((li) => li.querySelector("p.text")?.textContent);
    await waitFor(() => expect(texts()).toEqual(["second, by B", "first, by A"]));
    const item = (text: string) => screen.getByText(text).closest("li")!;
    expect(within(item("first, by A")).getByRole("button", { name: "Edit" })).toBeDefined();
    expect(within(item("first, by A")).getByRole("button", { name: "Delete" })).toBeDefined();
    expect(within(item("second, by B")).queryByRole("button", { name: "Edit" })).toBeNull();
    expect(within(item("second, by B")).queryByRole("button", { name: "Delete" })).toBeNull();

    // Compose: the post is at the top, pending until the screen's sync lands it.
    fireEvent.change(screen.getByPlaceholderText("Write a post"), { target: { value: "third, by A" } });
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    await waitFor(() => expect(texts()).toEqual(["third, by A", "second, by B", "first, by A"]));
    await waitFor(() => expect(screen.queryByText(/sending/)).toBeNull());
    expect(await ofType(a, g, "Post")).toHaveLength(3);
    expect(screen.getByPlaceholderText("Write a post")).toHaveProperty("value", "");
    await b.core.sync();
    expect((await ofType(b, g, "Post")).map((o) => (o.body.fields as { text: string }).text).sort()).toEqual(["first, by A", "second, by B", "third, by A"]);

    // Edit one's own.
    fireEvent.click(within(item("first, by A")).getByRole("button", { name: "Edit" }));
    const editor = screen.getAllByRole("textbox").find((t) => (t as HTMLTextAreaElement).value === "first, by A")!;
    fireEvent.change(editor, { target: { value: "first, by A, edited" } });
    fireEvent.click(screen.getByRole("button", { name: "Save" }));
    await screen.findByText("first, by A, edited");
    expect(within(item("first, by A, edited")).getByText(/\(edited\)/)).toBeDefined();
    await waitFor(() => expect(screen.queryByText(/sending/)).toBeNull());
    await b.core.sync();
    expect((await b.core.readObject(g, first))?.body).toEqual({ type: "Post", fields: { text: "first, by A, edited" } });

    // Delete one's own.
    fireEvent.click(within(item("third, by A")).getByRole("button", { name: "Delete" }));
    await waitFor(() => expect(texts()).toEqual(["second, by B", "first, by A, edited"]));
    expect(await ofType(a, g, "Post")).toHaveLength(2);
    await waitFor(() => expect(indicator().textContent).toBe(""));
    await b.core.sync();
    expect(await ofType(b, g, "Post")).toHaveLength(2);
    a.dispose();
    b.dispose();
  });

  it("F60 sign-in with nobody answering for it: said as the service out of reach with a retry, never as a failed login", async () => {
    const { A } = world.users();
    // A browser with a session the device never heard the identity of: only the sign-in service can say who it is.
    const a = world.anonymous();
    world.server.signIn("tok-unanswered", A);
    await a.core.setSessionToken("tok-unanswered");
    world.server.setOutageOf("kratos", true);
    expect(await failure(a.core.knownSession())).toMatchObject({ kind: "api", code: "unavailable" });
    window.history.replaceState(null, "", "/");
    render(<App module={world.module} open={async () => sessionOf(a.client)} leave={() => {}} />);
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toBe("The sign-in service cannot be reached, so this browser cannot tell who is signed in. Check the connection and try again.");
    expect(alert.textContent).not.toMatch(/sign-in failed|login|unavailable/i);
    expect(screen.queryByRole("link", { name: "Sign in with Basable" })).toBeNull();
    // Still out of reach: the same words again.
    fireEvent.click(screen.getByRole("button", { name: "Try again" }));
    await waitFor(() => expect(screen.getByRole("alert").textContent).toMatch(/^The sign-in service cannot be reached/));
    // Back: the retry signs in, and the groups screen is there.
    world.server.setOutageOf("kratos", false);
    fireEvent.click(screen.getByRole("button", { name: "Try again" }));
    await screen.findByText("No groups yet. Create one, or paste an invite link.");
    expect(screen.getByRole("link", { name: "Approvals" })).toBeDefined();
    expect(screen.queryByRole("alert")).toBeNull();
    expect((await a.core.knownSession())?.identity.id).toBe(A);
    a.dispose();
  });

  it("F64 sync indicator: an outage shows the offline state and clears when the server is back; a part of the server out of reach is offline too, not a failure", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    await newGroup(a, "Flaky");
    render(<Screen client={a.client}>{(sync) => <Groups client={a.client} sync={sync} />}</Screen>);
    await screen.findByRole("link", { name: "Flaky" });
    await waitFor(() => expect(indicator().textContent).toBe(""));

    world.server.setOutage(true);
    focus();
    await waitFor(() => expect(indicator().textContent).toBe("offline"));
    expect(indicator().getAttribute("title")).toBe(OFFLINE);
    // What the browser holds stays on the screen.
    expect(screen.getByRole("link", { name: "Flaky" })).toBeDefined();

    world.server.setOutage(false);
    focus();
    await waitFor(() => expect(indicator().textContent).toBe(""));
    expect(indicator().getAttribute("title")).toBeNull();

    // Only the relay is down: the groups are listed, the group's log is not reached. The core says unreachable, which is offline.
    world.server.setOutageOf("relay", true);
    const report = await a.core.sync();
    expect(report.failures.map((f) => f.kind)).toContain("unreachable");
    focus();
    await waitFor(() => expect(indicator().textContent).toBe("offline"));
    expect(indicator().getAttribute("title")).toBe(OFFLINE);
    world.server.setOutageOf("relay", false);
    focus();
    await waitFor(() => expect(indicator().textContent).toBe(""));
    expect(indicator().getAttribute("title")).toBeNull();
    a.dispose();
  });

  it("F65 sections: a group's screen offers Timeline, Chat, Photos, Lists, Notes, Calendar, Polls, Money, Map in that order; each opens its list", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    const g = await newGroup(a, "Everything");
    const make = (body: ObjectBody, parent?: string) => a.core.createObject(g, parent, body);
    await post(a, g, "a post");
    await make(body("Message", { text: "a message" }));
    await make(body("Album", { title: "An album" }));
    await make(body("TodoList", { title: "A list" }));
    await make(body("Note", { title: "A note" }));
    // Today, so the calendar shows it in the month it opens on.
    const now = new Date();
    const today = Date.UTC(now.getFullYear(), now.getMonth(), now.getDate());
    await make(body("Event", { title: "An event", starts: today, ends: today + 86_400_000, all_day: true, location: "", yearly: false }));
    await make(body("Poll", { question: "A poll?", kind: "Choice", options: [{ id: crypto.randomUUID(), text: "Yes", pos: 1 }], multi: false }));
    await make(body("ExpensePool", { title: "A pool", archived: false }));
    await make(body("Venue", { name: "A place", category: "Pub", address: "", url: "", notes: "" }));
    await a.core.sync();

    open(a, `/g/${g}`);
    await screen.findByRole("heading", { name: "Everything" });
    const sections = within(screen.getByRole("navigation", { name: "Sections" }));
    const titles = ["Timeline", "Chat", "Photos", "Lists", "Notes", "Calendar", "Polls", "Money", "Map"];
    expect(sections.getAllByRole("link").map((l) => l.textContent)).toEqual(titles);
    const paths = ["", "/chat", "/photos", "/lists", "/notes", "/calendar", "/polls", "/money", "/places"];
    expect(sections.getAllByRole("link").map((l) => l.getAttribute("href"))).toEqual(paths.map((p) => `/g/${g}${p}`));
    // A group opens on its timeline.
    expect(sections.getByRole("link", { name: "Timeline" }).getAttribute("aria-current")).toBe("page");
    expect(await screen.findByText("a post")).toBeDefined();

    // Each opens its list, at a path of its own.
    const shows = ["a post", "a message", "An album", "A list", "A note", "An event", "A poll?", "A pool", "A place"];
    for (const [i, title] of titles.entries()) {
      fireEvent.click(sections.getByRole("link", { name: title }));
      expect(window.location.pathname).toBe(`/g/${g}${paths[i]}`);
      expect(screen.getByRole("heading", { name: title, level: 2 })).toBeDefined();
      expect(sections.getByRole("link", { name: title }).getAttribute("aria-current")).toBe("page");
      expect(sections.getAllByRole("link").filter((l) => l.getAttribute("aria-current") === "page")).toHaveLength(1);
      expect(await within(document.querySelector("section.section") as HTMLElement).findByText(shows[i])).toBeDefined();
      // The other sections' content is not on the page.
      for (const other of shows.filter((_, j) => j !== i)) expect(screen.queryByText(other)).toBeNull();
    }

    // The path is the state: the page loaded again at a section's path opens that section,
    // and the back button returns to the one before.
    cleanup();
    open(a, `/g/${g}/lists`);
    await screen.findByRole("heading", { name: "Lists", level: 2 });
    expect(screen.getByText("A list")).toBeDefined();
    go(`/g/${g}/notes`);
    expect(screen.getByRole("heading", { name: "Notes", level: 2 })).toBeDefined();
    act(() => window.history.back());
    await screen.findByRole("heading", { name: "Lists", level: 2 });
    // A path the group does not have says so and keeps the sections.
    go(`/g/${g}/nowhere`);
    expect(screen.getByText("This group has no such page.")).toBeDefined();
    expect(within(screen.getByRole("navigation", { name: "Sections" })).getAllByRole("link")).toHaveLength(9);
    a.dispose();
  });

  it("F66 timeline, rich: a post with a photo shows the thumbnail; a comment and a reaction show under it; another member's post offers no edit or delete", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Rich");
    await addMember(a, b, g);
    await a.core.createObject(g, undefined, body("MemberProfile", { display_name: "Anna", avatar: [] }));
    await b.core.createObject(g, undefined, body("MemberProfile", { display_name: "Bob", avatar: [] }));
    const mine = await post(a, g, "the beach");
    const picture = { width: 4, height: 3, caption: "low tide", thumbnail: [...PNG] };
    const photo = await a.core.createObject(g, mine, body("Photo", picture));
    const bytes = Uint8Array.from({ length: 2000 }, (_, i) => (i * 31) % 256);
    await a.core.editObject(g, photo, body("Photo", { ...picture, full: await a.core.uploadFile(g, photo, "full", bytes) }));
    await syncAll(a, b);
    await post(b, g, "from Bob");
    const theirComment = await b.core.createObject(g, mine, body("Comment", { text: "lovely" }));
    await b.core.createObject(g, mine, body("Reaction", { emoji: "❤️" }));
    await syncAll(b, a);

    open(a, `/g/${g}`);
    await screen.findByText("the beach");
    const entry = (text: string) => screen.getByText(text).closest("ul.posts > li") as HTMLElement;
    const beach = within(entry("the beach"));

    // The photo's thumbnail, straight from the object's value, under the post it belongs to.
    const image = beach.getByRole("img", { name: "low tide" });
    expect(image.getAttribute("src")).toBe(`data:image/png;base64,${btoa(String.fromCharCode(...PNG))}`);
    expect(beach.getByText("low tide", { selector: "figcaption" })).toBeDefined();
    expect(within(entry("from Bob")).queryByRole("img")).toBeNull();

    // Bob's comment and reaction under it, with whose they are.
    const comment = within(beach.getByRole("list", { name: "Comments" })).getByText("lovely").closest("li")!;
    expect(within(comment).getByText(/^Bob · /)).toBeDefined();
    // The post's reactions as the core counts them per emoji, who reacted behind each.
    expect(within(beach.getByRole("list", { name: "Reactions" })).getAllByRole("listitem").map((li) => [li.textContent, li.getAttribute("title")])).toEqual([["❤️ 1", "Bob"]]);
    expect(within(entry("from Bob")).queryByRole("list", { name: "Comments" })).toBeNull();
    expect(within(entry("from Bob")).queryByRole("list", { name: "Reactions" })).toBeNull();

    // Edit and delete on one's own only: the post, and the comment under it.
    expect(within(entry("from Bob")).queryByRole("button", { name: "Edit" })).toBeNull();
    expect(within(entry("from Bob")).queryByRole("button", { name: "Delete" })).toBeNull();
    expect(within(comment).queryByRole("button", { name: "Edit" })).toBeNull();
    expect(within(comment).queryByRole("button", { name: "Delete" })).toBeNull();
    expect(beach.getAllByRole("button", { name: "Edit" })).toHaveLength(1);
    expect(beach.getAllByRole("button", { name: "Delete" })).toHaveLength(1);

    // Anna comments; her own comment is hers to edit.
    fireEvent.change(beach.getByRole("textbox", { name: "Write a comment" }), { target: { value: "thanks" } });
    fireEvent.click(beach.getByRole("button", { name: "Comment" }));
    const own = (await beach.findByText("thanks")).closest("li")!;
    expect(within(own).getByText(/^Anna · /)).toBeDefined();
    expect(within(own).getByRole("button", { name: "Edit" })).toBeDefined();
    expect(beach.getByRole("textbox", { name: "Write a comment" })).toHaveProperty("value", "");
    fireEvent.click(within(own).getByRole("button", { name: "Edit" }));
    fireEvent.change(beach.getByRole("textbox", { name: "Edit the comment" }), { target: { value: "thank you" } });
    fireEvent.click(beach.getByRole("button", { name: "Save" }));
    await beach.findByText("thank you");
    expect((await ofType(a, g, "Comment")).map((c) => (c.body.fields as { text: string }).text).sort()).toEqual(["lovely", "thank you"]);

    // Anna reacts: one reaction per person, so another choice changes it and the same takes it back.
    const reacted = () => within(beach.getByRole("list", { name: "Reactions" })).getAllByRole("listitem").map((li) => li.textContent);
    fireEvent.click(beach.getByRole("button", { name: "React with 👍" }));
    await waitFor(() => expect(reacted()).toEqual(["❤️ 1", "👍 1"]));
    expect(beach.getByRole("button", { name: "React with 👍" }).getAttribute("aria-pressed")).toBe("true");
    await waitFor(() => expect(beach.getByRole("button", { name: "React with 🎉" })).toHaveProperty("disabled", false));
    fireEvent.click(beach.getByRole("button", { name: "React with 🎉" }));
    await waitFor(() => expect(reacted()).toEqual(["❤️ 1", "🎉 1"]));
    expect(within(beach.getByRole("list", { name: "Reactions" })).getAllByRole("listitem").map((li) => [li.className, li.getAttribute("title")])).toEqual([["", "Bob"], ["mine", "Anna"]]);
    expect((await ofType(a, g, "Reaction")).filter((r) => r.author === A)).toHaveLength(1);
    await waitFor(() => expect(screen.queryByText(/sending/)).toBeNull());
    await b.core.sync();
    expect((await ofType(b, g, "Reaction")).map((r) => [r.author, (r.body.fields as { emoji: string }).emoji]).sort()).toEqual([[A, "🎉"], [B, "❤️"]].sort());
    expect((await ofType(b, g, "Comment")).map((c) => (c.body.fields as { text: string }).text).sort()).toEqual(["lovely", "thank you"]);
    await waitFor(() => expect(beach.getByRole("button", { name: "React with 🎉" })).toHaveProperty("disabled", false));
    fireEvent.click(beach.getByRole("button", { name: "React with 🎉" }));
    await waitFor(() => expect(reacted()).toEqual(["❤️ 1"]));
    expect(beach.getByRole("button", { name: "React with 🎉" }).getAttribute("aria-pressed")).toBe("false");

    // The full size comes through the core when the photo is opened.
    const shown: Blob[] = [];
    const revoked: string[] = [];
    URL.createObjectURL = (blob: Blob) => `blob:test/${shown.push(blob)}`;
    URL.revokeObjectURL = (url: string) => void revoked.push(url);
    fireEvent.click(beach.getByRole("button", { name: "Show low tide full size" }));
    await waitFor(() => expect(beach.getByRole("img", { name: "low tide" }).getAttribute("src")).toBe("blob:test/1"));
    expect(new Uint8Array(await shown[0].arrayBuffer())).toEqual(bytes);
    fireEvent.click(beach.getByRole("button", { name: "Show low tide small" }));
    await waitFor(() => expect(beach.getByRole("img", { name: "low tide" }).getAttribute("src")).toMatch(/^data:image\/png/));
    expect(revoked).toEqual(["blob:test/1"]);

    // Deleting the post takes what is under it along.
    await waitFor(() => expect(beach.getAllByRole("button", { name: "Delete" })[0]).toHaveProperty("disabled", false));
    fireEvent.click(beach.getAllByRole("button", { name: "Delete" })[0]);
    await waitFor(() => expect(screen.queryByText("the beach")).toBeNull());
    await waitFor(() => expect(indicator().textContent).toBe(""));
    await b.core.sync();
    expect(await b.core.readObject(g, photo)).toBeUndefined();
    expect(await b.core.readObject(g, theirComment)).toBeUndefined();
    expect(await ofType(b, g, "Reaction")).toEqual([]);
    expect((await ofType(b, g, "Post")).map((o) => (o.body.fields as { text: string }).text)).toEqual(["from Bob"]);
    a.dispose();
    b.dispose();
  });

  it("F65 sections, a viewer: every section shows what the group holds and offers no write", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Read only");
    const make = (value: ObjectBody, parent?: string) => a.core.createObject(g, parent, value);
    await make(body("MemberProfile", { display_name: "Anna", avatar: [] }));
    const p = await post(a, g, "a post");
    await make(body("Comment", { text: "a comment" }), p);
    await make(body("Reaction", { emoji: "🎉" }), p);
    await make(body("Photo", { width: 1, height: 1, caption: "on the post", thumbnail: [...PNG] }), p);
    await make(body("Message", { text: "a message" }));
    const album = await make(body("Album", { title: "An album" }));
    const photo = await make(body("Photo", { width: 1, height: 1, caption: "in the album", thumbnail: [...PNG] }), album);
    const list = await make(body("TodoList", { title: "A list" }));
    await make(body("TodoItem", { text: "an item", done: true, assignee: A, due: Date.UTC(2026, 11, 24), pos: 1 }), list);
    const note = await make(body("Note", { title: "A note" }));
    await a.core.saveNote(g, note, "the note's text");
    await make(body("Event", { title: "An event", starts: Date.UTC(2026, 11, 24), ends: Date.UTC(2026, 11, 25), all_day: true, location: "", yearly: false }));
    await make(body("Poll", { question: "A poll?", kind: "Choice", options: [{ id: crypto.randomUUID(), text: "An option", pos: 1 }], multi: false }));
    const pool = a.core.generalPoolId(g);
    await a.core.createObjectWithId(g, pool, undefined, body("ExpensePool", { title: "General", archived: false }));
    const tickets = await make(body("Expense", { amount: 9000, currency: "EUR", paid_by: A, participants: [{ user_id: A, share: 0 }], split: "Equal", kind: "Ticket", description: "a concert", date: Date.UTC(2026, 10, 3) }), pool);
    const share = await make(body("TicketShare", { holder_user_id: A, holder_name: "", status: "Held" }), tickets);
    await a.core.editObject(g, share, body("TicketShare", { holder_user_id: A, holder_name: "", status: "Held", file: await a.core.uploadFile(g, share, "file", Uint8Array.of(1, 2, 3)) }));
    await make(body("Settlement", { from: A, to: A === B ? A : B, amount: 100, currency: "EUR", date: Date.UTC(2026, 10, 4) }), pool);
    await make(body("Venue", { name: "A place", category: "Pub", address: "", url: "", notes: "" }));
    await a.core.sync();
    await addMember(a, b, g, "viewer");

    open(b, `/g/${g}`);
    await screen.findByText("a post");
    expect(screen.getByText("You read this group only.")).toBeDefined();
    const main = () => screen.getByRole("main");
    /** What on the screen could change the group: a field, a choice, a file, or a button that is not for looking. */
    const writes = () => [
      // What narrows the view (the timeline's "Show") changes nothing of the group.
      ...[...main().querySelectorAll("form, textarea, select, input:not([disabled])")].filter((e) => !e.closest("label")?.textContent?.startsWith("Show")),
      ...within(main())
        .queryAllByRole("button")
        .filter((x) => !/^(Show .* (full size|small)|Fetch the ticket of .*|Leave the group|Export .*)$/.test(x.getAttribute("aria-label") ?? x.textContent ?? "")),
    ].map((e) => `${e.tagName.toLowerCase()} ${e.getAttribute("aria-label") ?? e.textContent}`);

    const pages: [string, string][] = [
      ["", "a comment"],
      ["/chat", "a message"],
      ["/photos", "An album"],
      [`/photos/${album}`, "An album"],
      [`/photos/${album}/${photo}`, "in the album"],
      ["/lists", "A list"],
      [`/lists/${list}`, "an item"],
      ["/notes", "A note"],
      [`/notes/${note}`, "A note"],
      ["/calendar/2026-12", "An event"],
      ["/polls", "An option"],
      ["/money", "General"],
      [`/money/${pool}`, "a concert"],
      ["/places", "A place"],
      ["/members", "Anna"],
      ["/invite", "An admin of the group invites. Ask one of them for a link."],
      ["/settings", "This group has no description."],
    ];
    for (const [path, shown] of pages) {
      go(`/g/${g}${path}`);
      await waitFor(() => expect(within(main()).getAllByText(shown).length, path).toBeGreaterThan(0));
      expect(writes(), path || "/").toEqual([]);
    }
    // What a viewer reads is all there: the reaction, the tick as it stands, who does it and when, the ticket's file to fetch.
    go(`/g/${g}`);
    await waitFor(() => expect(within(screen.getByRole("list", { name: "Reactions" })).getByRole("listitem").textContent).toBe("🎉 1"));
    go(`/g/${g}/lists/${list}`);
    expect(screen.getByRole("checkbox", { name: "an item" })).toMatchObject({ checked: true, disabled: true });
    expect(screen.getByText(/^Anna · due .*24/)).toBeDefined();
    go(`/g/${g}/notes/${note}`);
    await waitFor(() => expect(screen.getByLabelText("The note").textContent).toBe("the note's text"));
    go(`/g/${g}/money/${pool}`);
    expect(await screen.findByRole("button", { name: "Fetch the ticket of Anna" })).toBeDefined();
    expect(within(screen.getByRole("list", { name: "Tickets of a concert" })).getByText("held")).toBeDefined();
    // The core is the backstop: a viewer's write and a viewer's file are refused before anything is sent (F36).
    expect(await failure(b.core.uploadFile(g, photo, "full", Uint8Array.of(1, 2, 3)))).toMatchObject({ kind: "forbidden" });
    expect(await failure(b.core.attachFile(g, photo, "full", Uint8Array.of(1, 2, 3)))).toMatchObject({ kind: "forbidden" });
    // Nothing of theirs waits to be sent, and the group goes on syncing.
    expect((await b.core.listObjects(g)).some((o) => o.pending)).toBe(false);
    expect((await b.core.sync()).failures).toEqual([]);

    // Made a member, the same screens offer what a member may do.
    await a.core.setMemberRole(g, B, "member");
    go(`/g/${g}`);
    focus();
    await screen.findByRole("textbox", { name: "Write a post" });
    expect(screen.queryByText("You read this group only.")).toBeNull();
    expect(await screen.findByRole("group", { name: "React" })).toBeDefined();
    a.dispose();
    b.dispose();
  });
});

// Not a scenario of 03-testing.md: what the app does when the core is
// closed under a screen that is still there ("Remember this browser"
// reopens the core; a test disposes its browser before the unmount). A
// call into a freed wasm core is an uncaught "null pointer passed to rust"
// that never answers, which is how this suite used to fail now and then.
describe("a screen whose client was closed", () => {
  it("asks the closed core for nothing: no sync on focus, no read after one, what it showed stays", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    await newGroup(a, "Family");
    render(<Screen client={a.client}>{(sync) => <Groups client={a.client} sync={sync} />}</Screen>);
    await screen.findByRole("link", { name: "Family" });
    await waitFor(() => expect(indicator().textContent).toBe(""));

    a.dispose();
    focus();
    fireEvent.change(screen.getByPlaceholderText("A new group's name"), { target: { value: "Never made" } });
    fireEvent.click(screen.getByRole("button", { name: "Create" }));
    await a.client.freed();
    await act(() => new Promise((r) => setTimeout(r, 20)));
    expect(screen.getByRole("link", { name: "Family" })).toBeDefined();
    expect(screen.queryByText(/closed/)).toBeNull();
    expect(indicator().textContent).toBe("");
    expect(screen.getByRole("button", { name: "Create" })).toHaveProperty("disabled", false);
  });

  it("a sync in flight when the client closes finishes, and the screen is not told", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    await newGroup(a, "Friends");
    render(<Screen client={a.client}>{(sync) => <Groups client={a.client} sync={sync} />}</Screen>);
    await screen.findByRole("link", { name: "Friends" });
    await waitFor(() => expect(indicator().textContent).toBe(""));

    focus();
    expect(indicator().textContent).toBe("syncing…");
    a.dispose();
    await a.client.freed();
    await act(() => new Promise((r) => setTimeout(r, 20)));
    expect(screen.getByRole("link", { name: "Friends" })).toBeDefined();
    expect(screen.queryByText(/closed/)).toBeNull();
  });

  it("a write made while a sync is in flight is sent by the sync that follows it", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    render(<Screen client={a.client}>{(sync) => <Groups client={a.client} sync={sync} />}</Screen>);
    await screen.findByText("No groups yet. Create one, or paste an invite link.");
    await waitFor(() => expect(indicator().textContent).toBe(""));

    // The sync of this focus is under way when the group is created.
    focus();
    expect(indicator().textContent).toBe("syncing…");
    fireEvent.change(screen.getByPlaceholderText("A new group's name"), { target: { value: "Late" } });
    fireEvent.click(screen.getByRole("button", { name: "Create" }));
    await screen.findByRole("link", { name: "Late" });
    await waitFor(() => expect(indicator().textContent).toBe(""));
    await waitFor(() => expect(screen.queryByText("new")).toBeNull());
    const g = (await a.core.listGroups())[0].id;
    expect(await a.core.readObject(g, a.core.groupProfileId(g))).toMatchObject({ pending: false });
    a.dispose();
  });
});
