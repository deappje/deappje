import { IDBFactory } from "fake-indexeddb";
import { describe, expect, it } from "vitest";
import { eraseIndexedDbStorage, memoryStorage, openIndexedDbStorage } from "./storage";

const bytes = (...b: number[]) => Uint8Array.from(b);

describe("memoryStorage", () => {
  it("round-trips blobs and lists keys by prefix in order", () => {
    const s = memoryStorage();
    s.put("k/b", bytes(2));
    s.put("k/a", bytes(1));
    s.put("p/x", bytes(3));
    expect(s.get("k/a")).toEqual(bytes(1));
    expect(s.get("missing")).toBeUndefined();
    expect(s.keys("k/")).toEqual(["k/a", "k/b"]);
    expect(s.keys("")).toEqual(["k/a", "k/b", "p/x"]);
    s.delete("k/a");
    expect(s.keys("k/")).toEqual(["k/b"]);
    expect(s.size).toBe(2);
  });
});

describe("openIndexedDbStorage", () => {
  it("answers from memory at once and comes back whole after a reopen", async () => {
    const factory = new IDBFactory();
    const first = await openIndexedDbStorage("test", factory);
    first.put("k/g1/1", bytes(1, 2, 3));
    first.put("k/g1/2", bytes(4));
    first.put("p/d", bytes(5));
    first.delete("k/g1/2");
    // Synchronous answers, before anything landed.
    expect(first.get("k/g1/1")).toEqual(bytes(1, 2, 3));
    expect(first.keys("k/")).toEqual(["k/g1/1"]);
    await first.flushed();
    first.close();

    const second = await openIndexedDbStorage("test", factory);
    expect(second.keys("")).toEqual(["k/g1/1", "p/d"]);
    expect(second.get("k/g1/1")).toEqual(bytes(1, 2, 3));
    expect(second.get("k/g1/2")).toBeUndefined();
    second.put("k/g1/1", bytes(9));
    await second.flushed();
    second.close();

    const third = await openIndexedDbStorage("test", factory);
    expect(third.get("k/g1/1")).toEqual(bytes(9));
    third.close();
  });

  it("is erased: every row is gone and the database with it", async () => {
    const factory = new IDBFactory();
    const kept = await openIndexedDbStorage("test", factory);
    kept.put("k/g1/1", bytes(1, 2, 3));
    kept.put("o/g1/x", bytes(4));
    await kept.flushed();
    kept.close();
    expect((await factory.databases()).map((d) => d.name)).toEqual(["test"]);

    await eraseIndexedDbStorage("test", factory);
    expect(await factory.databases()).toEqual([]);
    const after = await openIndexedDbStorage("test", factory);
    expect(after.keys("")).toEqual([]);
    after.close();
  });

  it("is erased under a connection that stays open: the rows are gone at once, the database when that connection closes", async () => {
    const factory = new IDBFactory();
    const kept = await openIndexedDbStorage("test", factory);
    kept.put("k/g1/1", bytes(1, 2, 3));
    await kept.flushed();
    kept.close();
    // Another tab of an older version of the app: it does not close when asked to.
    const other = await new Promise<IDBDatabase>((resolve, reject) => {
      const open = factory.open("test", 1);
      open.onsuccess = () => resolve(open.result);
      open.onerror = () => reject(open.error);
    });
    await eraseIndexedDbStorage("test", factory);
    const left = await new Promise<number>((resolve, reject) => {
      const count = other.transaction("blobs", "readonly").objectStore("blobs").count();
      count.onsuccess = () => resolve(count.result);
      count.onerror = () => reject(count.error);
    });
    expect(left).toBe(0);
    other.close();
  });

  it("a connection of this app lets another tab's erasing through: it closes when asked to", async () => {
    const factory = new IDBFactory();
    const open = await openIndexedDbStorage("test", factory);
    open.put("k/g1/1", bytes(1));
    await open.flushed();
    // Not closed here: the erasing asks, and the connection goes.
    await eraseIndexedDbStorage("test", factory);
    expect(await factory.databases()).toEqual([]);
  });

  it("keeps databases apart by name", async () => {
    const factory = new IDBFactory();
    const a = await openIndexedDbStorage("a", factory);
    a.put("x", bytes(1));
    await a.flushed();
    const b = await openIndexedDbStorage("b", factory);
    expect(b.keys("")).toEqual([]);
    a.close();
    b.close();
  });
});
