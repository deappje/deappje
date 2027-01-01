import { IDBFactory } from "fake-indexeddb";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ClientClosed, forgetBrowser, isClientClosed, openKept } from "./client";
import { isSealed } from "./seams/sealed";
import { openDatabase } from "./seams/storage";
import { addMember, failure, newGroup, post, profile, toHex, World } from "./testing";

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

  it("a remembered browser keeps nothing unsealed: the device secret and every row, the group key among them, are ciphertext in IndexedDB", async () => {
    const { A } = world.users();
    const factory = new IDBFactory();
    const { strings } = localStrings();
    const a = await world.remembered(factory, strings, A);
    const g = await a.core.createGroup();
    await a.core.createObject(g, undefined, profile("Sealed"));
    await a.core.createObject(g, undefined, { type: "Post", fields: { text: "kept in this browser" } });
    expect((await a.core.sync()).failures).toEqual([]);
    await a.client.flush();
    a.client.dispose();
    await a.client.freed();

    // What the core holds in memory, as the same browser reads it back: the group's key among it.
    const opened = await openKept({ factory, strings });
    const groupKey = opened.storage.get(opened.storage.keys("k/")[0]);
    // The key and the device that wrapped it (the core's key record since 2027-01-01).
    expect(groupKey).toHaveLength(48);
    const names = opened.storage.keys("");
    expect(names.length).toBeGreaterThan(2);
    opened.storage.close();

    // What IndexedDB holds: no value is plain bytes, and neither the key nor the secret is in any of them.
    const rows = await everything(factory, "deappje", "blobs");
    expect([...rows.keys()].sort()).toEqual(names);
    const device = await everything(factory, "deappje-device", "device");
    expect([...device.keys()].sort()).toEqual(["sealing-key", "x25519-secret"]);
    expect((device.get("sealing-key") as CryptoKey).extractable).toBe(false);
    const sealed = [...rows.values(), device.get("x25519-secret")];
    for (const value of sealed) {
      expect(value).not.toBeInstanceOf(Uint8Array);
      expect(isSealed(value)).toBe(true);
      if (!isSealed(value)) throw new Error("not sealed");
      const kept = toHex(new Uint8Array(value.sealed));
      expect(kept).not.toContain(toHex(groupKey!));
      expect(kept).not.toContain(toHex(a.deviceSecret));
    }
  });

  it("a remembered browser whose sealing key is gone starts as a new device: another secret, an empty store, and not under the old device's id", async () => {
    const { A } = world.users();
    const factory = new IDBFactory();
    const { strings, values } = localStrings();
    const a = await world.remembered(factory, strings, A);
    const g = await a.core.createGroup();
    await a.core.createObject(g, undefined, profile("Lost"));
    await a.client.flush();
    const device = await a.core.deviceId();
    expect(values.get("deappje.secret.device_id")).toBe(device);
    a.client.dispose();
    await a.client.freed();

    // The browser can no longer read the key it kept (a profile restored elsewhere).
    const db = await openDatabase("deappje-device", "device", factory);
    const tx = db.transaction("device", "readwrite");
    tx.objectStore("device").delete("sealing-key");
    await new Promise<void>((resolve) => (tx.oncomplete = () => resolve()));
    db.close();

    const opened = await openKept({ factory, strings });
    expect(opened.secret).not.toEqual(a.deviceSecret);
    expect(opened.storage.keys("")).toEqual([]);
    expect(values.has("deappje.secret.device_id")).toBe(false);
    await opened.storage.flushed();
    opened.storage.close();
    expect((await everything(factory, "deappje", "blobs")).size).toBe(0);
  });

  it("a remembered browser is forgotten: its secret, its store and what it kept in localStorage are erased, once its client is freed", async () => {
    const { A } = world.users();
    const factory = new IDBFactory();
    const { strings, values } = localStrings([["deappje.remember", "1"], ["deappje.quality", "high"], ["another-app.setting", "kept"]]);
    const a = await world.remembered(factory, strings, A);
    const g = await a.core.createGroup();
    await a.core.createObject(g, undefined, profile("Kept"));
    await a.core.createObject(g, undefined, { type: "Post", fields: { text: "kept in this browser" } });
    expect((await a.core.sync()).failures).toEqual([]);
    await a.client.flush();
    // What a remembered browser keeps: the device secret, the store with the group's key and rows, the core's secrets.
    expect((await factory.databases()).map((d) => d.name).sort()).toEqual(["deappje", "deappje-device"]);
    expect([...values.keys()].sort()).toEqual(["another-app.setting", "deappje.quality", "deappje.remember", "deappje.secret.device_id", "deappje.secret.identity", "deappje.secret.session_token"]);
    const before = await openKept({ factory, strings });
    expect(before.secret).toEqual(a.deviceSecret);
    expect(before.storage.keys("k/").length).toBe(1);
    expect(before.storage.keys("").length).toBeGreaterThan(1);
    before.storage.close();

    // Freed means the database is closed behind the last write: nothing lands after the erasing.
    void a.core.createObject(g, undefined, { type: "Post", fields: { text: "written as the tab closes" } }).catch(() => {});
    a.client.dispose();
    await a.client.freed();
    await forgetBrowser({ factory, strings });
    expect(await factory.databases()).toEqual([]);
    expect([...values.keys()]).toEqual(["another-app.setting"]);
    // Opened again it is another device that holds nothing.
    const after = await openKept({ factory, strings });
    expect(after.secret).not.toEqual(a.deviceSecret);
    expect(after.storage.keys("")).toEqual([]);
    after.storage.close();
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

/** A `localStorage` of a test's own: what the core's secrets and the app's preferences are kept in. */
function localStrings(initial: [string, string][] = []) {
  const values = new Map<string, string>(initial);
  const strings = {
    getItem: (name: string) => values.get(name) ?? null,
    setItem: (name: string, value: string) => void values.set(name, value),
    removeItem: (name: string) => void values.delete(name),
    key: (i: number) => [...values.keys()][i] ?? null,
    get length() {
      return values.size;
    },
  };
  return { strings, values };
}

/** Every value of a database's store as IndexedDB holds it, by key. */
async function everything(factory: IDBFactory, name: string, store: string): Promise<Map<string, unknown>> {
  const db = await openDatabase(name, store, factory);
  const from = db.transaction(store, "readonly").objectStore(store);
  const [keys, values] = await Promise.all(
    [from.getAllKeys(), from.getAll()].map(
      (r) =>
        new Promise<unknown[]>((resolve, reject) => {
          r.onsuccess = () => resolve(r.result as unknown[]);
          r.onerror = () => reject(r.error);
        }),
    ),
  );
  db.close();
  return new Map(keys.map((key, i) => [String(key), values[i]]));
}
