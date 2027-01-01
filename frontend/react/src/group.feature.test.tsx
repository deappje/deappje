// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { App, sessionOf } from "./App";
import { type Client, type LiveLocation, LOGOUT_FLOW_URL, LOGOUT_URL } from "./core";
import { body, type Fields } from "./core/objects";
import { addMember, addOwnDevice, type Browser, failure, fields, kratosModel, newGroup, ofType, post, profile, syncAll, World } from "./core/testing";
import { THUMBNAIL_MAX_BYTES } from "./media/image";
import { deviceQuality, uploadQuality } from "./media/quality";
import { fixedImage, readEncoded, scanQr } from "./media/testing";
import { sharedUntil } from "./screens/group/positions";
import { focus, go, indicator, leave, open } from "./screens/testing";

// Feature suite, "Screens", what a group has beside its sections and the
// device's own page (F85-F87 of docs/01-deappje/03-testing.md).

let world: World;
beforeAll(async () => {
  world = await World.open(85);
});
afterAll(() => world?.free());
afterEach(leave);

/** A member's phone sharing its position: when its last fix was taken, and until when it shares. */
interface Share {
  user_id: string;
  recorded_at_ms: number;
  until_ms: number;
}

/**
 * The browser `b`, its core answering `liveLocations` for `g` with what the
 * phones of `shares` make the core answer, beside what it holds itself:
 * each up to its end, its age on the world's clock. The browser's core has
 * no sharing calls (08-map.md, L8) and the world has no phone, so this
 * stands in for one; the core's own rules are its F98. Its syncs are counted.
 */
function withPhones(b: Browser, g: string, shares: Map<string, Share>): { browser: Browser; syncs: () => number } {
  let syncs = 0;
  const real = b.client.core;
  const core = new Proxy(real, {
    get(target, name) {
      if (name === "sync")
        return () => {
          syncs += 1;
          return target.sync();
        };
      if (name === "liveLocations")
        return async (groupId: string): Promise<LiveLocation[]> => {
          const held = await target.liveLocations(groupId);
          const now = world.clock.nowMs();
          const phones = groupId !== g ? [] : [...shares.values()].filter((s) => s.until_ms > now);
          return [...held, ...phones.map((s) => ({ ...s, geo: { lat: 52.370216, lng: 4.895168 }, accuracy_m: 12, age_ms: now - s.recorded_at_ms, mine: s.user_id === b.userId }))];
        };
      return Reflect.get(target, name);
    },
  });
  const client: Client = {
    ...b.client,
    core,
    get closed() {
      return b.client.closed;
    },
  };
  return { browser: { ...b, client, core }, syncs: () => syncs };
}

/** The screen's own sync is done and nothing waits to be sent. */
async function settled() {
  await waitFor(() => expect(indicator().textContent).toBe(""));
  await waitFor(() => expect(document.querySelector(".pending")).toBeNull());
}

describe("a group's members, invites and settings", () => {
  it("F85 members: the members with roles; an admin changes a role, and removes a member, after which the keys are rotated; a member edits only their own profile; leaving removes the group from the list", async () => {
    const { A, B, C } = world.users();
    const [a, b, c] = [await world.browser(A), await world.browser(B), await world.browser(C)];
    const g = await newGroup(a, "Members");
    await addMember(a, b, g);
    await addMember(a, c, g);
    await a.core.createObject(g, undefined, body("MemberProfile", { display_name: "Anna", avatar: [] }));
    await b.core.createObject(g, undefined, body("MemberProfile", { display_name: "Bob", avatar: [] }));
    await c.core.createObject(g, undefined, body("MemberProfile", { display_name: "Cleo", avatar: [] }));
    await syncAll(a, b, c, a, b);

    open(a, `/g/${g}/members`);
    const members = () => within(screen.getByRole("list", { name: "Members" }));
    await screen.findByRole("list", { name: "Members" });
    const rows = () => members().getAllByRole("listitem").map((li) => [li.querySelector("strong")!.textContent, li.querySelector(".meta")!.textContent!.split(" · ")[0]]);
    const row = (name: string) => within(members().getByText(name, { selector: "strong" }).closest("li") as HTMLElement);
    expect(rows()).toEqual([["Anna", "admin"], ["Bob", "member"], ["Cleo", "member"]]);
    expect(row("Anna").getByText(/\(you\)/)).toBeDefined();
    expect(row("Bob").getByText(/ · joined /)).toBeDefined();
    expect(within(screen.getByRole("navigation", { name: "Group" })).getByRole("link", { name: "Members" }).getAttribute("aria-current")).toBe("page");
    // An admin has a role and a removal for everyone but themselves.
    expect(row("Anna").queryByRole("combobox")).toBeNull();
    expect(row("Anna").queryByRole("button")).toBeNull();

    // An admin changes a role: Bob reads only, then writes again.
    fireEvent.change(row("Bob").getByRole("combobox", { name: "Role of Bob" }), { target: { value: "viewer" } });
    await waitFor(() => expect(rows()[1]).toEqual(["Bob", "viewer"]));
    expect((await b.core.listGroups()).find((x) => x.id === g)?.role).toBe("viewer");
    expect(await failure(post(b, g, "as a viewer"))).toMatchObject({ kind: "forbidden" });
    await waitFor(() => expect(row("Bob").getByRole("combobox", { name: "Role of Bob" })).toHaveProperty("disabled", false));
    fireEvent.change(row("Bob").getByRole("combobox", { name: "Role of Bob" }), { target: { value: "member" } });
    await waitFor(() => expect(rows()[1]).toEqual(["Bob", "member"]));
    expect((await b.core.listGroups()).find((x) => x.id === g)?.role).toBe("member");

    // An admin removes a member, asked twice; the keys are rotated after it.
    await waitFor(() => expect(row("Cleo").getByRole("button", { name: "Remove Cleo" })).toHaveProperty("disabled", false));
    fireEvent.click(row("Cleo").getByRole("button", { name: "Remove Cleo" }));
    expect((await a.core.listMembers(g)).map((m) => m.user_id)).toEqual([A, B, C]);
    fireEvent.click(row("Cleo").getByRole("button", { name: "Keep" }));
    fireEvent.click(row("Cleo").getByRole("button", { name: "Remove Cleo" }));
    fireEvent.click(row("Cleo").getByRole("button", { name: "Remove Cleo for good" }));
    await waitFor(() => expect(rows()).toEqual([["Anna", "admin"], ["Bob", "member"]]));
    expect((await a.core.listMembers(g)).map((m) => m.user_id)).toEqual([A, B]);
    await settled();
    // What is written from now on is under the new key: Bob, who got it, reads it; Cleo does not.
    const after = await post(a, g, "after Cleo left");
    await syncAll(a, b);
    expect((await b.core.readObject(g, after))?.body).toEqual({ type: "Post", fields: { text: "after Cleo left" } });
    await c.core.sync().catch(() => {});
    expect(await c.core.readObject(g, after)).toBeUndefined();
    expect((await ofType(c, g, "Post")).map((o) => o.id)).not.toContain(after);

    // One's own profile, and only one's own: the name the others see, a birthday, a picture.
    expect(screen.getAllByRole("form")).toHaveLength(1);
    const profile = within(screen.getByRole("form", { name: "Your profile" }));
    expect(profile.getByLabelText("Name")).toHaveProperty("value", "Anna");
    fireEvent.change(profile.getByLabelText("Name"), { target: { value: "Anna B" } });
    fireEvent.change(profile.getByLabelText("Month of birth"), { target: { value: "5" } });
    fireEvent.click(profile.getByRole("button", { name: "Save the profile" }));
    expect(screen.getByRole("alert").textContent).toBe("A birthday is a month and a day; the year is optional.");
    fireEvent.change(profile.getByLabelText("Day of birth"), { target: { value: "17" } });
    fireEvent.change(profile.getByLabelText("Picture"), { target: { files: [fixedImage(800, 800)] } });
    await screen.findByRole("img", { name: "Your picture" });
    fireEvent.click(screen.getByRole("button", { name: "Save the profile" }));
    await waitFor(() => expect(rows()[0]).toEqual(["Anna B", "admin"]));
    await settled();
    await b.core.sync();
    const mine = fields<Fields["MemberProfile"]>(await b.core.readObject(g, a.core.memberProfileId(g, A)));
    expect(mine).toMatchObject({ display_name: "Anna B", birthday: { month: 5, day: 17 } });
    expect(mine.birthday!.year).toBeUndefined();
    expect(mine.avatar.length).toBeGreaterThan(0);
    expect(mine.avatar.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
    expect(readEncoded(Uint8Array.from(mine.avatar))).toMatchObject({ width: 320, height: 320 });
    expect(row("Anna B").getByRole("presentation", { hidden: true }).getAttribute("src")).toMatch(/^data:/);
    expect((await ofType(b, g, "MemberProfile")).filter((p) => p.author === A)).toHaveLength(1);
    expect(fields<Fields["MemberProfile"]>(await b.core.readObject(g, b.core.memberProfileId(g, B))).display_name).toBe("Bob");

    // A member who is no admin sees the roles and changes none; their profile form is their own.
    cleanup();
    open(b, `/g/${g}/members`);
    await screen.findByRole("list", { name: "Members" });
    expect(rows()).toEqual([["Anna B", "admin"], ["Bob", "member"]]);
    expect(row("Bob").getByText(/\(you\)/)).toBeDefined();
    expect(members().queryByRole("combobox")).toBeNull();
    expect(members().queryByRole("button")).toBeNull();
    expect(within(screen.getByRole("form", { name: "Your profile" })).getByLabelText("Name")).toHaveProperty("value", "Bob");
    expect(screen.getAllByRole("form")).toHaveLength(1);

    // Leaving, asked twice, removes the group from the list.
    fireEvent.click(screen.getByRole("button", { name: "Leave the group" }));
    fireEvent.click(screen.getByRole("button", { name: "Stay" }));
    expect((await a.core.listMembers(g)).map((m) => m.user_id)).toEqual([A, B]);
    fireEvent.click(screen.getByRole("button", { name: "Leave the group" }));
    fireEvent.click(screen.getByRole("button", { name: "Leave for good" }));
    await screen.findByText("No groups yet. Create one, or paste an invite link.");
    expect(window.location.pathname).toBe("/");
    expect(await b.core.listGroups()).toEqual([]);
    expect((await a.core.listMembers(g)).map((m) => m.user_id)).toEqual([A]);
    for (const x of [a, b, c]) x.dispose();
  });

  it("F86 invite: creating an invite shows the link and a QR that decodes to it", async () => {
    const { A, B, C } = world.users();
    const [a, b, c] = [await world.browser(A), await world.browser(B), await world.browser(C)];
    const g = await newGroup(a, "Inviting");
    const copied: string[] = [];
    Object.defineProperty(navigator, "clipboard", { configurable: true, value: { writeText: async (text: string) => void copied.push(text) } });

    open(a, `/g/${g}`);
    await screen.findByRole("heading", { name: "Inviting" });
    fireEvent.click(within(screen.getByRole("navigation", { name: "Group" })).getByRole("link", { name: "Invite" }));
    expect(window.location.pathname).toBe(`/g/${g}/invite`);
    expect(screen.getByRole("heading", { name: "Invite", level: 2 })).toBeDefined();
    const form = within(screen.getByRole("form", { name: "A new invite" }));
    expect(screen.queryByRole("img")).toBeNull();

    // A viewer's invite that works once.
    fireEvent.change(form.getByLabelText("They join as"), { target: { value: "viewer" } });
    fireEvent.change(form.getByLabelText("The link stops working"), { target: { value: "7" } });
    fireEvent.change(form.getByLabelText(/^How often it works/), { target: { value: "1" } });
    fireEvent.click(form.getByRole("button", { name: "Create the invite" }));
    const shown = await screen.findByText(new RegExp(`^${window.location.origin}/join/`), { selector: "code" });
    const link = shown.textContent!;
    expect(link).toMatch(new RegExp(`^${window.location.origin}/join/[^/#]+#[^#]+$`));

    // The QR is the link: a camera reads exactly what is written beside it.
    expect(scanQr(screen.getByRole("img", { name: "QR code of the invite link" }))).toBe(link);
    await settled();

    // And the link is an invite: Bob joins through it as a viewer, vouched for by its secret.
    const joined = await b.core.join(link);
    expect(joined.group_id).toBe(g);
    expect((await b.core.listGroups()).find((x) => x.id === g)).toMatchObject({ role: "viewer", holds_keys: false });
    expect((await a.core.pendingKeyRequests()).filter((r) => r.group_id === g).map((r) => r.invite_verified)).toEqual([true]);
    // It worked once, as it said.
    expect((await failure(c.core.join(link))).message).toMatch(/used up/);

    // Handing it on: copied as it stands.
    fireEvent.click(screen.getByRole("button", { name: "Copy the link" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Copied."));
    expect(copied).toEqual([link]);

    // Another invite is another link, and the QR follows it.
    fireEvent.change(form.getByLabelText("They join as"), { target: { value: "member" } });
    fireEvent.change(form.getByLabelText("The link stops working"), { target: { value: "0" } });
    fireEvent.change(form.getByLabelText(/^How often it works/), { target: { value: "" } });
    await waitFor(() => expect(form.getByRole("button", { name: "Create the invite" })).toHaveProperty("disabled", false));
    fireEvent.click(form.getByRole("button", { name: "Create the invite" }));
    await waitFor(() => expect(screen.getByText(new RegExp(`^${window.location.origin}/join/`), { selector: "code" }).textContent).not.toBe(link));
    const second = screen.getByText(new RegExp(`^${window.location.origin}/join/`), { selector: "code" }).textContent!;
    expect(scanQr(screen.getByRole("img", { name: "QR code of the invite link" }))).toBe(second);
    expect(screen.getByRole("status").textContent).toBe("");
    await settled();
    expect((await c.core.join(second)).group_id).toBe(g);
    expect((await c.core.listGroups()).find((x) => x.id === g)?.role).toBe("member");
    // Each invite's secret is an object of the group, sent, so every holder can vouch.
    expect((await ofType(a, g, "InviteSecret")).map((o) => o.pending)).toEqual([false, false]);

    // What is no number of times is refused in the form.
    fireEvent.change(form.getByLabelText(/^How often it works/), { target: { value: "twice" } });
    fireEvent.click(form.getByRole("button", { name: "Create the invite" }));
    expect(screen.getByRole("alert").textContent).toMatch(/whole number/);
    expect(await ofType(a, g, "InviteSecret")).toHaveLength(2);
    for (const x of [a, b, c]) x.dispose();
  });

  it("F87 settings: editing the group's name and retention shows after a sync on the other device; the device page shows the fingerprint and a QR; sign out returns to sign-in", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Old name");
    await addMember(a, b, g);

    open(a, `/g/${g}/settings`);
    const form = () => within(screen.getByRole("form", { name: "The group" }));
    await screen.findByRole("form", { name: "The group" });
    expect(form().getByLabelText("Name")).toHaveProperty("value", "Old name");
    // Twelve months unless the group says otherwise; a group that is no subgroup has no kind to choose.
    expect(form().getByLabelText("Chat messages are kept")).toHaveProperty("value", "12");
    expect(form().queryByLabelText("This subgroup is")).toBeNull();
    fireEvent.change(form().getByLabelText("Name"), { target: { value: "" } });
    fireEvent.click(form().getByRole("button", { name: "Save the group" }));
    expect(screen.getByRole("alert").textContent).toBe("The group needs a name.");
    fireEvent.change(form().getByLabelText("Name"), { target: { value: "New name" } });
    fireEvent.change(form().getByLabelText("Description"), { target: { value: "Everyone from the old street" } });
    fireEvent.change(form().getByLabelText("Chat messages are kept"), { target: { value: "3" } });
    fireEvent.change(form().getByLabelText("Picture"), { target: { files: [fixedImage(640, 480)] } });
    await screen.findByRole("img", { name: "The group's picture" });
    fireEvent.click(form().getByRole("button", { name: "Save the group" }));
    await screen.findByRole("heading", { name: "New name", level: 1 });
    await settled();

    // After a sync the other device has it, and shows it.
    await b.core.sync();
    const profile = fields<Fields["GroupProfile"]>(await b.core.readObject(g, b.core.groupProfileId(g)));
    expect(profile).toMatchObject({ name: "New name", description: "Everyone from the old street", message_retention_months: 3, kind: "Group" });
    expect(readEncoded(Uint8Array.from(profile.avatar))).toMatchObject({ width: 320, height: 240 });
    expect(profile.avatar.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
    cleanup();
    open(b, `/g/${g}`);
    await screen.findByRole("heading", { name: "New name", level: 1 });
    go(`/g/${g}/settings`);
    expect(form().getByLabelText("Name")).toHaveProperty("value", "New name");
    expect(form().getByLabelText("Chat messages are kept")).toHaveProperty("value", "3");
    expect(form().getByLabelText("Description")).toHaveProperty("value", "Everyone from the old street");
    // An edit of another field from here keeps what the first device set.
    fireEvent.change(form().getByLabelText("Chat messages are kept"), { target: { value: "0" } });
    fireEvent.click(form().getByRole("button", { name: "Save the group" }));
    await waitFor(async () => expect(fields<Fields["GroupProfile"]>(await b.core.readObject(g, b.core.groupProfileId(g))).message_retention_months).toBe(0));
    await settled();
    await a.core.sync();
    expect(fields<Fields["GroupProfile"]>(await a.core.readObject(g, a.core.groupProfileId(g)))).toMatchObject({ name: "New name", message_retention_months: 0, avatar: profile.avatar });

    // The upload quality for this group is this browser's own: nothing of it is written to the group.
    const before = (await b.core.listObjects(g)).map((o) => [o.id, o.edited_at_ms]);
    expect(uploadQuality(g)).toBe("standard");
    expect(within(screen.getByLabelText("Upload quality for this group")).getAllByRole("option").map((o) => o.textContent)).toEqual(["As this browser's: Standard (1600 px)", "Standard (1600 px)", "High (2560 px)", "Original (the file as picked)"]);
    // The setting says what original keeps.
    expect(screen.getByText(/Original uploads the file whole/)).toBeDefined();
    fireEvent.change(screen.getByLabelText("Upload quality for this group"), { target: { value: "high" } });
    expect(uploadQuality(g)).toBe("high");
    expect(uploadQuality("another-group")).toBe("standard");
    expect((await b.core.listObjects(g)).map((o) => [o.id, o.edited_at_ms])).toEqual(before);
    cleanup();

    // The device page, in the app itself: the fingerprint, and the pairing code as a QR.
    const left: string[] = [];
    const copied: string[] = [];
    Object.defineProperty(navigator, "clipboard", { configurable: true, value: { writeText: async (text: string) => void copied.push(text) } });
    const kratos = kratosModel();
    const session = { client: a.client, identity: { id: A } };
    const opened = async () => session;
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={opened} leave={(url) => void left.push(url)} http={kratos.http} />);
    await screen.findByRole("heading", { name: "This browser" });
    const fingerprint = await a.core.fingerprint();
    expect(fingerprint).toMatch(/^[0-9a-z]{4}-[0-9a-z]{4}-[0-9a-z]{4}$/);
    await waitFor(() => expect(document.querySelector(".fingerprint-large")!.textContent).toBe(fingerprint));
    // The QR is the core's pairing code, and the same text is beside it to copy where there is no camera.
    const pairing = await a.core.pairingCode();
    expect(pairing).toMatch(new RegExp(`^deappje://pair/${await a.core.deviceId()}/[0-9a-f]{64}/[0-9a-f]{64}$`));
    expect(scanQr(screen.getByRole("img", { name: "QR code for pairing this browser" }))).toBe(pairing);
    expect(screen.getByText(pairing, { selector: "code" })).toBeDefined();
    fireEvent.click(screen.getByRole("button", { name: "Copy the code" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe("Copied."));
    expect(copied).toEqual([pairing]);
    expect(screen.getByText(await a.core.deviceId())).toBeDefined();
    // This browser's upload quality, for every group without one of its own.
    expect(screen.getByLabelText("Upload quality")).toHaveProperty("value", "standard");
    expect(screen.getByText(/Original uploads the file whole/)).toBeDefined();
    fireEvent.change(screen.getByLabelText("Upload quality"), { target: { value: "original" } });
    expect(deviceQuality()).toBe("original");
    expect(uploadQuality("another-group")).toBe("original");
    expect(uploadQuality(g)).toBe("high");

    // Signing out while the sign-in service cannot be asked ends nothing, and the screen says so:
    // nobody looks signed out while the cookie's session lives.
    expect(screen.getByRole("link", { name: "Groups" })).toBeDefined();
    kratos.setDown("offline");
    fireEvent.click(screen.getByRole("button", { name: "Sign out" }));
    expect((await screen.findByRole("alert")).textContent).toBe("Signing out did not work: the sign-in service could not be reached. You are still signed in here, and so is anyone who opens this browser. Try again.");
    expect(screen.getByRole("heading", { name: "This browser" })).toBeDefined();
    expect(screen.queryByRole("link", { name: "Sign in with Basable" })).toBeNull();
    expect((await a.core.knownSession())?.identity.id).toBe(A);
    expect(kratos.signedIn).toBe(true);
    expect(left).toEqual([]);
    // The same when a proxy answers with nobody behind it, or Kratos refuses.
    kratos.setDown(503);
    fireEvent.click(screen.getByRole("button", { name: "Sign out" }));
    await waitFor(() => expect(screen.getByRole("alert").textContent).toMatch(/^Signing out did not work: the sign-in service answered 503\. You are still signed in here/));
    expect(kratos.signedIn).toBe(true);
    kratos.setDown(undefined);

    // Sign out returns to sign-in: Kratos ends the cookie's session, by the flow's token, and only then
    // is the core's session over and the page loaded again from the start.
    fireEvent.click(screen.getByRole("button", { name: "Sign out" }));
    await screen.findByRole("link", { name: "Sign in with Basable" });
    expect(screen.queryByRole("link", { name: "Groups" })).toBeNull();
    expect(screen.queryByRole("heading", { name: "This browser" })).toBeNull();
    expect(screen.queryByRole("alert")).toBeNull();
    expect(kratos.signedIn).toBe(false);
    expect(kratos.asked.slice(-2)).toEqual([`GET ${LOGOUT_FLOW_URL}`, `GET ${LOGOUT_URL}?token=ory_lo_model`]);
    expect(left).toEqual(["/"]);
    expect(window.location.pathname).toBe("/");
    expect(await a.core.restoreSession()).toBeUndefined();
    expect(await failure(post(a, g, "signed out"))).toMatchObject({ kind: "not_signed_in" });
    b.dispose();
  });

  it("F61 groups, subgroups: a subgroup is made from its group's settings and listed under it", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const family = await newGroup(a, "Family");
    await newGroup(a, "Colleagues");
    await addMember(a, b, family);

    open(a, `/g/${family}/settings`);
    const form = within(await screen.findByRole("form", { name: "A new subgroup" }));
    fireEvent.change(form.getByLabelText("Its name"), { target: { value: "A present for Bob" } });
    fireEvent.click(form.getByRole("button", { name: "Create the subgroup" }));
    // It opens: a group of its own, where its settings offer what only a subgroup has.
    await screen.findByRole("heading", { name: "A present for Bob", level: 1 });
    const sub = (await a.core.listGroups()).find((x) => x.parent_group_id === family)!;
    expect(window.location.pathname).toBe(`/g/${sub.id}`);
    expect(sub).toMatchObject({ holds_keys: true, role: "admin" });
    await settled();
    go(`/g/${sub.id}/settings`);
    const kind = within(screen.getByRole("form", { name: "The group" })).getByLabelText("This subgroup is");
    expect(kind).toHaveProperty("value", "Group");
    fireEvent.change(kind, { target: { value: "Chat" } });
    fireEvent.click(screen.getByRole("button", { name: "Save the group" }));
    await waitFor(async () => expect(fields<Fields["GroupProfile"]>(await a.core.readObject(sub.id, a.core.groupProfileId(sub.id))).kind).toBe("Chat"));
    await settled();

    // A side chat is listed with its parent's chat, and is its chat and nothing else.
    go(`/g/${family}/chat`);
    const side = within(await screen.findByRole("navigation", { name: "Side chats" }));
    expect(side.getAllByRole("link").map((l) => [l.textContent, l.getAttribute("href")])).toEqual([["A present for Bob", `/g/${sub.id}/chat`]]);
    fireEvent.click(side.getByRole("link", { name: "A present for Bob" }));
    await screen.findByRole("heading", { name: "A present for Bob", level: 1 });
    expect(within(screen.getByRole("navigation", { name: "Sections" })).getAllByRole("link").map((l) => l.textContent)).toEqual(["Chat"]);
    go(`/g/${sub.id}`);
    expect(await screen.findByRole("heading", { name: "Chat", level: 2 })).toBeDefined();
    expect(screen.getByRole("textbox", { name: "Write a message" })).toBeDefined();

    // In the list it stands under its group; the others keep their order around it.
    go("/");
    await screen.findByRole("link", { name: "A present for Bob" });
    const list = () => within(screen.getByRole("main")).getAllByRole("listitem").map((li) => [li.querySelector("a")!.textContent, li.querySelector(".meta")!.textContent, li.style.paddingLeft]);
    await waitFor(() => expect(list().map((row) => row[0]).sort()).toEqual(["A present for Bob", "Colleagues", "Family"]));
    const rows = list();
    const at = (name: string) => rows.findIndex((row) => row[0] === name);
    expect(at("A present for Bob")).toBe(at("Family") + 1);
    expect(rows[at("A present for Bob")].slice(1)).toEqual(["subgroup", "1.5rem"]);
    expect(rows[at("Family")].slice(1)).toEqual(["", ""]);
    expect(rows[at("Colleagues")].slice(1)).toEqual(["", ""]);
    // Its members are its own: Bob, in the group above it, is not in it and does not see it.
    expect((await a.core.listMembers(sub.id)).map((m) => m.user_id)).toEqual([A]);
    expect((await b.core.listGroups()).map((x) => x.id)).toEqual([family]);
    a.dispose();
    b.dispose();
  });

  it("F78 devices: a group's devices with whose they are; one's own other device is taken out and the keys rotated; a browser that is not remembered takes itself out when it signs out", async () => {
    const { A, B } = world.users();
    const [a, a2, b] = [await world.browser(A), await world.browser(A), await world.browser(B)];
    const g = await newGroup(a, "Devices");
    await addMember(a, b, g);
    await addOwnDevice(a, a2, g);
    await a.core.createObject(g, undefined, body("MemberProfile", { display_name: "Anna", avatar: [] }));
    await b.core.createObject(g, undefined, body("MemberProfile", { display_name: "Bob", avatar: [] }));
    await syncAll(a, b, a, a2);

    open(a, `/g/${g}/members`);
    const devices = () => within(screen.getByRole("region", { name: "Devices" }));
    // Every holder as the core lists it: whose, the platform, the fingerprint its own screen shows, and which is this one.
    const listed = await a.core.listDevices(g);
    await waitFor(() => expect(devices().getAllByRole("listitem")).toHaveLength(3));
    expect(devices().getAllByRole("listitem").map((li) => [li.querySelector("strong")!.textContent, li.querySelector("code")!.textContent, /\(this browser\)/.test(li.textContent!)])).toEqual(listed.map((d) => [d.user_id === A ? "Anna" : "Bob", d.fingerprint, d.this_device]));
    expect(listed.filter((d) => d.this_device).map((d) => d.fingerprint)).toEqual([await a.core.fingerprint()]);
    // Only one's own other device can be taken out.
    const other = await a2.core.fingerprint();
    expect(devices().getAllByRole("button").map((x) => x.getAttribute("aria-label"))).toEqual([`Take out the web device ${other}`]);
    fireEvent.click(devices().getByRole("button", { name: `Take out the web device ${other}` }));
    expect(devices().getByRole("alert").textContent).toMatch(/has to be approved again/);
    expect(await a.core.listDevices(g)).toHaveLength(3);
    fireEvent.click(devices().getByRole("button", { name: "Take it out" }));
    await waitFor(() => expect(devices().getAllByRole("listitem")).toHaveLength(2));
    expect((await a.core.listDevices(g)).map((d) => d.fingerprint)).not.toContain(other);
    await settled();
    // The keys were rotated after it: what is written now, Bob reads and the device taken out does not get.
    const after = await post(a, g, "after the device was taken out");
    await syncAll(a, b);
    expect(await b.core.readObject(g, after)).toBeDefined();
    await a2.core.sync().catch(() => {});
    expect(await a2.core.readObject(g, after)).toBeUndefined();
    cleanup();

    // A browser that is not remembered is a device for one session: signing out takes it out of the group's devices.
    const a3 = await world.browser(A);
    await addOwnDevice(a, a3, g);
    const mine = await a3.core.deviceId();
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).toContain(mine);
    const kratos = kratosModel();
    const session = { client: a3.client, identity: { id: A } };
    const opened = async () => session;
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={opened} leave={() => {}} http={kratos.http} />);
    await screen.findByRole("heading", { name: "This browser" });
    expect(screen.getByText(/^This browser is not remembered: signing out takes it out of your devices/)).toBeDefined();
    // With the sign-in service out of reach nothing is undone: still signed in, still a device.
    kratos.setDown("offline");
    fireEvent.click(screen.getByRole("button", { name: "Sign out" }));
    await screen.findByRole("alert");
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).toContain(mine);
    kratos.setDown(undefined);
    fireEvent.click(screen.getByRole("button", { name: "Sign out" }));
    await screen.findByRole("link", { name: "Sign in with Basable" });
    expect(kratos.signedIn).toBe(false);
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).not.toContain(mine);
    expect(await a3.core.listObjects(g)).toEqual([]);
    expect(await a3.core.restoreSession()).toBeUndefined();
    for (const x of [a, a2, b]) x.dispose();
  });

  it("F79 deleting: a parent's member is added to a subgroup; an admin deletes a group for everyone and a person their account, each asked first with what is lost", async () => {
    const { A, B, C } = world.users();
    const [a, b, c] = [await world.browser(A), await world.browser(B), await world.browser(C)];
    const g = await newGroup(a, "Family");
    await addMember(a, b, g);
    await b.core.createObject(g, undefined, body("MemberProfile", { display_name: "Bob", avatar: [] }));
    await syncAll(b, a);
    const sub = await a.core.createGroup(g);
    await a.core.createObject(sub, undefined, profile("Surprise"));
    await a.core.sync();

    // In the subgroup, someone of the group above is added without an invite, as a member or a viewer.
    open(a, `/g/${sub}/members`);
    const form = within(await screen.findByRole("form", { name: "Add someone from the group above" }));
    await waitFor(() => expect(within(form.getByLabelText("Who")).getAllByRole("option").map((o) => o.textContent)).toEqual(["Choose…", "Bob"]));
    fireEvent.change(form.getByLabelText("Who"), { target: { value: B } });
    fireEvent.change(form.getByLabelText("As"), { target: { value: "viewer" } });
    fireEvent.click(form.getByRole("button", { name: "Add to this subgroup" }));
    await waitFor(() => expect(within(screen.getByRole("list", { name: "Members" })).getAllByRole("listitem")).toHaveLength(2));
    expect((await a.core.listMembers(sub)).map((m) => [m.user_id, m.role]).sort()).toEqual([[A, "admin"], [B, "viewer"]].sort());
    await waitFor(() => expect(within(form.getByLabelText("Who")).getAllByRole("option").map((o) => o.textContent)).toEqual(["Everyone of it is here already"]));
    // Bob's device holds the parent's key, so it gets the subgroup's by itself: nobody is asked to approve.
    await b.core.sync();
    await a.core.sync();
    await b.core.sync();
    expect((await b.core.listGroups()).find((x) => x.id === sub)).toMatchObject({ holds_keys: true, role: "viewer" });
    expect(await a.core.pendingKeyRequests()).toEqual([]);
    // A group that is no subgroup has no such form: it is joined by invite.
    go(`/g/${g}/members`);
    await screen.findByRole("region", { name: "Devices" });
    expect(screen.queryByRole("form", { name: "Add someone from the group above" })).toBeNull();

    // Deleting the group is an admin's: a member is not offered it.
    cleanup();
    open(b, `/g/${g}/settings`);
    await screen.findByRole("button", { name: "Export this group" });
    expect(screen.queryByRole("button", { name: "Delete this group" })).toBeNull();
    cleanup();
    open(a, `/g/${g}/settings`);
    fireEvent.click(await screen.findByRole("button", { name: "Delete this group" }));
    // Asked first, with what is lost.
    expect(screen.getByRole("alert").textContent).toMatch(/^This deletes Family and its subgroups for everyone, with everything in them/);
    expect((await a.core.listGroups()).map((x) => x.id).sort()).toEqual([g, sub].sort());
    fireEvent.click(screen.getByRole("button", { name: "Keep it" }));
    expect(screen.queryByRole("alert")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Delete this group" }));
    fireEvent.click(screen.getByRole("button", { name: "Delete it for everyone" }));
    await screen.findByText("No groups yet. Create one, or paste an invite link.");
    expect(window.location.pathname).toBe("/");
    expect(await a.core.listGroups()).toEqual([]);
    expect(await a.core.listObjects(g)).toEqual([]);
    // Bob's next sync is told both are gone, deleted.
    expect((await b.core.sync()).groups_gone.map((x) => [x.group_id, x.deleted]).sort()).toEqual([[g, true], [sub, true]].sort());
    cleanup();

    // A person deletes their account from the device page: asked first, then signed out with nothing left here.
    const alone = await newGroup(c, "Alone");
    const left: string[] = [];
    const kratos = kratosModel();
    const session = { client: c.client, identity: { id: C } };
    const opened = async () => session;
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={opened} leave={(url) => void left.push(url)} http={kratos.http} />);
    await screen.findByRole("heading", { name: "This browser" });
    fireEvent.click(screen.getByRole("button", { name: "Delete my account" }));
    expect(screen.getByRole("alert").textContent).toMatch(/^This deletes your account for good\./);
    fireEvent.click(screen.getByRole("button", { name: "Keep my account" }));
    expect((await c.core.listGroups()).map((x) => x.id)).toEqual([alone]);
    fireEvent.click(screen.getByRole("button", { name: "Delete my account" }));
    fireEvent.click(screen.getByRole("button", { name: "Delete my account for good" }));
    await screen.findByRole("link", { name: "Sign in with Basable" });
    // The cookie's session is ended with the account, and the page loaded again from the start.
    await waitFor(() => expect(left).toEqual(["/"]));
    expect(kratos.signedIn).toBe(false);
    expect(await c.core.listObjects(alone)).toEqual([]);
    expect(await failure(c.core.listGroups())).toBeDefined();
    cleanup();

    // With the sign-in service out of reach the account is deleted all the same, and the screen says what is left of the session.
    const down = kratosModel();
    down.setDown("offline");
    const gone: string[] = [];
    const bSession = { client: b.client, identity: { id: B } };
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={async () => bSession} leave={(url) => void gone.push(url)} http={down.http} />);
    await screen.findByRole("heading", { name: "This browser" });
    fireEvent.click(screen.getByRole("button", { name: "Delete my account" }));
    fireEvent.click(screen.getByRole("button", { name: "Delete my account for good" }));
    await screen.findByRole("link", { name: "Sign in with Basable" });
    expect(screen.getByRole("alert").textContent).toBe("Your account is deleted, but this browser's session could not be ended: the sign-in service could not be reached. It ends when the deletion is done; until then, close this browser or try again from the sign-in it shows.");
    expect(gone).toEqual([]);
    expect(await failure(b.core.listGroups())).toBeDefined();
    for (const x of [a, b]) x.dispose();
  });

  it("live positions (08-map.md, L8): the members screen says who shares their position, how long ago it was taken and until when, never where; it is read again at every sync, and one past its end is gone, between two syncs too", async () => {
    const { A, B, C } = world.users();
    const [a, b, c] = [await world.browser(A), await world.browser(B), await world.browser(C)];
    const g = await newGroup(a, "Positions");
    await addMember(a, b, g);
    await addMember(a, c, g);
    await a.core.createObject(g, undefined, body("MemberProfile", { display_name: "Anna", avatar: [] }));
    await b.core.createObject(g, undefined, body("MemberProfile", { display_name: "Bob", avatar: [] }));
    await c.core.createObject(g, undefined, body("MemberProfile", { display_name: "Cleo", avatar: [] }));
    await syncAll(a, b, c, a);
    // Nobody's phone shares: the core answers none, and the screen says how sharing starts.
    expect(await a.core.liveLocations(g)).toEqual([]);
    const shares = new Map<string, Share>();
    const { browser, syncs } = withPhones(a, g, shares);
    open(browser, `/g/${g}/members`);
    const section = () => within(screen.getByRole("region", { name: "Positions" }));
    await screen.findByText("Nobody shares their position here now. Sharing is started on a phone, for a set time.");
    await settled();

    // Bob's and Cleo's phones share, and so does one of Anna's own: the next sync shows them.
    const MINUTE = 60_000;
    const now = world.clock.nowMs();
    shares.set(B, { user_id: B, recorded_at_ms: now - 3 * MINUTE, until_ms: now + 60 * MINUTE });
    shares.set(C, { user_id: C, recorded_at_ms: now - 30_000, until_ms: now + 15 * MINUTE });
    shares.set(A, { user_id: A, recorded_at_ms: now - 2 * 60 * MINUTE, until_ms: now + 6 * 60 * MINUTE });
    focus();
    const rows = () => within(screen.getByRole("list", { name: "Shared positions" })).getAllByRole("listitem").map((li) => [li.querySelector("strong")!.textContent, li.querySelector(".meta")!.textContent]);
    const until = (who: string) => sharedUntil(shares.get(who)!.until_ms, world.clock.nowMs());
    await waitFor(() =>
      expect(rows()).toEqual([
        ["You", `taken 2 hours ago · ${until(A)}`],
        ["Bob", `taken 3 minutes ago · ${until(B)}`],
        ["Cleo", `taken just now · ${until(C)}`],
      ]),
    );
    expect(section().getByText(/, from another of your devices/)).toBeDefined();
    // Never where: no coordinates, no link to a map, and no way to share from here.
    expect(document.body.textContent).not.toMatch(/52\.37|4\.89|accuracy|metres/);
    expect([...document.querySelectorAll("a")].map((l) => l.getAttribute("href") ?? "").filter((href) => /geo:|map/i.test(href))).toEqual([]);
    expect(section().queryAllByRole("button")).toEqual([]);
    expect(screen.queryByRole("button", { name: /share|stop/i })).toBeNull();

    // Bob's phone moved: read again at the next sync, his position is new.
    shares.set(B, { ...shares.get(B)!, recorded_at_ms: world.clock.nowMs() });
    focus();
    await waitFor(() => expect(rows()[1]).toEqual(["Bob", `taken just now · ${until(B)}`]));

    // A quarter of an hour on, Cleo's share has ended: at the next sync she is gone, and Bob's fix is as old as that.
    world.clock.advance(16 * MINUTE);
    focus();
    await waitFor(() => expect(rows().map((r) => r[0])).toEqual(["You", "Bob"]));
    expect(rows()[1]).toEqual(["Bob", `taken 16 minutes ago · ${until(B)}`]);

    // Bob's share ends in a few seconds. The screen asks the core again when it does, with no sync in between.
    shares.set(B, { ...shares.get(B)!, until_ms: world.clock.nowMs() + 3000 });
    focus();
    await waitFor(() => expect(rows()[1]).toEqual(["Bob", `taken 16 minutes ago · ${until(B)}`]));
    await settled();
    const before = syncs();
    world.clock.advance(10_000);
    await waitFor(() => expect(rows().map((r) => r[0])).toEqual(["You"]));
    expect(syncs()).toBe(before);
    for (const x of [a, b, c]) x.dispose();
  });

  it("F52 offline start: the app opens on what the browser holds and says it is not fresh; a viewer is a viewer without a network (F19)", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const mine = await newGroup(a, "Writes here");
    const theirs = await newGroup(a, "Reads here");
    await addMember(a, b, mine);
    await addMember(a, b, theirs, "viewer");
    await a.core.createObject(mine, undefined, body("MemberProfile", { display_name: "Anna", avatar: [] }));
    await post(a, mine, "held before the network went");
    await post(a, theirs, "read only, also offline");
    await syncAll(a, b);
    // The app has listed the groups and their members while it could, as it does on every screen.
    expect((await b.core.knownGroups()).fresh).toBe(true);
    for (const g of [mine, theirs]) expect((await b.core.knownMembers(g)).fresh).toBe(true);

    // The tab is opened again with no network at all: no word to the server gets through.
    world.server.setOffline(true);
    const again = world.reopened(b);
    const opened = async () => sessionOf(again.client);
    window.history.replaceState(null, "", "/");
    render(<App module={world.module} open={opened} leave={() => {}} />);
    // It opens on the groups it last heard of, by the names it holds, and says so.
    await screen.findByRole("link", { name: "Writes here" });
    expect(screen.getByRole("link", { name: "Reads here" })).toBeDefined();
    expect(screen.getByText(/^The server could not be reached\. This is what the browser held when it last could/)).toBeDefined();
    expect(screen.getByText("As this browser last heard it: the server could not be reached.")).toBeDefined();
    await waitFor(() => expect(indicator().textContent).toBe("offline"));
    expect((await again.core.knownSession())?.fresh).toBe(false);

    // A group opens on what the browser holds; its members and the person's role are as last heard.
    fireEvent.click(screen.getByRole("link", { name: "Writes here" }));
    await screen.findByText("held before the network went");
    expect(screen.getByText(/^The server could not be reached: this is what the browser holds/)).toBeDefined();
    // What is written goes into the outbox and shows as waiting.
    fireEvent.change(screen.getByRole("textbox", { name: "Write a post" }), { target: { value: "written without a network" } });
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    const written = (await screen.findByText("written without a network", { selector: "p.text" })).closest("li") as HTMLElement;
    expect(within(written).getByText(/ · sending/)).toBeDefined();
    go(`/g/${mine}/members`);
    await waitFor(() => expect(within(screen.getByRole("list", { name: "Members" })).getAllByRole("listitem").map((li) => li.querySelector("strong")!.textContent)).toEqual(["Anna", B.slice(0, 8)]));
    // A viewer is a viewer without a network: the role is known, and no write is offered.
    go(`/g/${theirs}`);
    await screen.findByText("read only, also offline");
    expect(screen.getByText("You read this group only.")).toBeDefined();
    expect(screen.queryByRole("textbox", { name: "Write a post" })).toBeNull();
    expect(await failure(post(again, theirs, "refused offline too"))).toMatchObject({ kind: "forbidden" });

    // The network is back: the next sync gets through, the server answers who is signed in, and nothing says stale any more.
    world.server.setOffline(false);
    act(() => {
      window.dispatchEvent(new Event("focus"));
    });
    await waitFor(() => expect(indicator().textContent).toBe(""));
    await waitFor(() => expect(screen.queryByText(/^The server could not be reached/)).toBeNull());
    expect((await again.core.knownSession())?.fresh).toBe(true);
    await a.core.sync();
    expect((await ofType(a, mine, "Post")).map((o) => fields<Fields["Post"]>(o).text).sort()).toEqual(["held before the network went", "written without a network"]);
    for (const x of [a, b]) x.dispose();
  });
});
