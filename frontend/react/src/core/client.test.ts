import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ClientClosed, isClientClosed } from "./client";
import { addMember, failure, newGroup, post, World } from "./testing";

// The client's lifetime (client.ts): `dispose` closes at once and frees the
// wasm core only when nothing is in flight. Freed under a call, the core
// fails it over seams that are gone; called when freed, it throws "null
// pointer passed to rust" where nobody can catch it and never answers.

let world: World;
beforeAll(async () => {
  world = await World.open(31);
});
afterAll(() => world.free());

describe("the client's lifetime", () => {
  it("a call after dispose is refused with ClientClosed and never reaches the core", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    const g = await newGroup(a, "Closed");
    expect(a.client.closed).toBe(false);
    a.dispose();
    expect(a.client.closed).toBe(true);
    await a.client.freed();

    const refused = await failure(a.core.listGroups());
    expect(refused).toBeInstanceOf(ClientClosed);
    expect(isClientClosed(refused)).toBe(true);
    expect(await failure(a.core.sync())).toBeInstanceOf(ClientClosed);
    expect(await failure(a.core.listObjects(g))).toBeInstanceOf(ClientClosed);
    // The id derivations answer at once, so they throw.
    expect(() => a.core.groupProfileId(g)).toThrow(ClientClosed);
    expect(() => a.core.memberProfileId(g, A)).toThrow(ClientClosed);
    expect(() => a.core.generalPoolId(g)).toThrow(ClientClosed);
    // A dropped refusal is no unhandled rejection, and a second dispose is nothing.
    void a.core.listGroups();
    a.dispose();
    a.core.free();
  });

  it("dispose lets the calls in flight finish over their seams, then frees", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "In flight");
    await addMember(a, b, g);
    const p = await post(a, g, "written before the close");
    let freed = false;
    void a.client.freed().then(() => (freed = true));

    const sync = a.core.sync();
    const groups = a.core.listGroups();
    a.dispose();
    expect(freed).toBe(false);
    // Refused from here on, while the two before it run to their end.
    expect(await failure(a.core.readObject(g, p))).toBeInstanceOf(ClientClosed);
    expect((await sync).failures).toEqual([]);
    expect((await groups).map((x) => x.id)).toEqual([g]);
    await a.client.freed();
    expect(freed).toBe(true);

    // What the sync in flight carried is on the server: the other member reads it.
    await b.core.sync();
    expect((await b.core.readObject(g, p))?.body).toEqual({ type: "Post", fields: { text: "written before the close" } });
    b.dispose();
  });

  it("freeing the core itself closes the client", async () => {
    const { A } = world.users();
    const a = await world.browser(A);
    a.core.free();
    expect(a.client.closed).toBe(true);
    await a.client.freed();
    expect(await failure(a.core.deviceId())).toBeInstanceOf(ClientClosed);
  });
});
