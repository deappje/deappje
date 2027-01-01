import { IDBFactory } from "fake-indexeddb";
import { describe, expect, it } from "vitest";
import { isSealed, newSealingKey, type Sealing, sealingWith } from "./sealed";
import { eraseIndexedDbStorage, memoryStorage, openIndexedDbStorage } from "./storage";

const bytes = (...b: number[]) => Uint8Array.from(b);

/** A sealing under a key of its own: one browser's. */
const newSealing = async (): Promise<Sealing> => sealingWith(await newSealingKey());

/** Every value of the `blobs` store as IndexedDB holds it, by key. */
async function raw(factory: IDBFactory, name: string): Promise<Map<string, unknown>> {
  const db = await new Promise<IDBDatabase>((resolve, reject) => {
    const open = factory.open(name, 1);
    open.onupgradeneeded = () => open.result.createObjectStore("blobs");
    open.onsuccess = () => resolve(open.result);
    open.onerror = () => reject(open.error);
  });
  const store = db.transaction("blobs", "readonly").objectStore("blobs");
  const [keys, values] = await Promise.all(
    [store.getAllKeys(), store.getAll()].map(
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

/** Writes values into the `blobs` store as they are, as an earlier version of the app did. */
async function writeRaw(factory: IDBFactory, name: string, rows: Record<string, unknown>): Promise<void> {
  const db = await new Promise<IDBDatabase>((resolve, reject) => {
    const open = factory.open(name, 1);
    open.onupgradeneeded = () => open.result.createObjectStore("blobs");
    open.onsuccess = () => resolve(open.result);
    open.onerror = () => reject(open.error);
  });
  const tx = db.transaction("blobs", "readwrite");
  for (const [key, value] of Object.entries(rows)) tx.objectStore("blobs").put(value, key);
  await new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
  db.close();
}

/** Whether `needle` occurs in `hay`. */
function holds(hay: Uint8Array, needle: Uint8Array): boolean {
  outer: for (let i = 0; i + needle.length <= hay.length; i++) {
    for (let j = 0; j < needle.length; j++) if (hay[i + j] !== needle[j]) continue outer;
    return true;
  }
  return false;
}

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
    const sealing = await newSealing();
    const first = await openIndexedDbStorage(sealing, "test", factory);
    first.put("k/g1/1", bytes(1, 2, 3));
    first.put("k/g1/2", bytes(4));
    first.put("p/d", bytes(5));
    first.delete("k/g1/2");
    // Synchronous answers, before anything landed.
    expect(first.get("k/g1/1")).toEqual(bytes(1, 2, 3));
    expect(first.keys("k/")).toEqual(["k/g1/1"]);
    await first.flushed();
    first.close();

    const second = await openIndexedDbStorage(sealing, "test", factory);
    expect(second.keys("")).toEqual(["k/g1/1", "p/d"]);
    expect(second.get("k/g1/1")).toEqual(bytes(1, 2, 3));
    expect(second.get("k/g1/2")).toBeUndefined();
    second.put("k/g1/1", bytes(9));
    await second.flushed();
    second.close();

    const third = await openIndexedDbStorage(sealing, "test", factory);
    expect(third.get("k/g1/1")).toEqual(bytes(9));
    third.close();
  });

  it("keeps every row sealed: what IndexedDB holds is ciphertext that opens under this browser's key only, and under its own name only", async () => {
    const factory = new IDBFactory();
    const sealing = await newSealing();
    // A group key, as the core writes it under k/, and a row.
    const groupKey = Uint8Array.from({ length: 32 }, (_, i) => 200 - i);
    const row = new TextEncoder().encode("what a member wrote, as the core keeps it");
    const first = await openIndexedDbStorage(sealing, "test", factory);
    first.put("k/g1/1", groupKey);
    first.put("o/g1/x", row);
    await first.flushed();
    first.close();

    const kept = await raw(factory, "test");
    expect([...kept.keys()]).toEqual(["k/g1/1", "o/g1/x"]);
    for (const [name, plain] of [["k/g1/1", groupKey], ["o/g1/x", row]] as const) {
      const value = kept.get(name);
      expect(value).not.toBeInstanceOf(Uint8Array);
      expect(isSealed(value)).toBe(true);
      if (!isSealed(value)) throw new Error("not sealed");
      // The ciphertext is the plaintext's length and the tag, and holds nothing of it.
      expect(value.sealed.byteLength).toBe(plain.length + 16);
      expect(holds(new Uint8Array(value.sealed), plain.slice(0, 8))).toBe(false);
    }
    // A nonce of its own per value.
    expect((kept.get("k/g1/1") as { iv: Uint8Array }).iv).not.toEqual((kept.get("o/g1/x") as { iv: Uint8Array }).iv);

    // The same browser reads it back whole.
    const again = await openIndexedDbStorage(sealing, "test", factory);
    expect(again.unreadable).toBe(0);
    expect(again.get("k/g1/1")).toEqual(groupKey);
    expect(again.get("o/g1/x")).toEqual(row);
    again.close();

    // A row moved under another name does not open there: the name is authenticated.
    await writeRaw(factory, "test", { "k/g2/1": kept.get("k/g1/1") });
    const moved = await openIndexedDbStorage(sealing, "test", factory);
    expect(moved.unreadable).toBe(1);
    expect(moved.get("k/g2/1")).toBeUndefined();
    expect(moved.get("k/g1/1")).toEqual(groupKey);
    await moved.flushed();
    moved.close();
    expect([...(await raw(factory, "test")).keys()]).toEqual(["k/g1/1", "o/g1/x"]);

    // Under another key nothing opens: the rows are dropped, never handed to the core as they are.
    const other = await openIndexedDbStorage(await newSealing(), "test", factory);
    expect(other.unreadable).toBe(2);
    expect(other.keys("")).toEqual([]);
    await other.flushed();
    other.close();
    expect((await raw(factory, "test")).size).toBe(0);
  });

  it("reads the rows an earlier version kept as plain bytes, and seals them where they lie", async () => {
    const factory = new IDBFactory();
    const sealing = await newSealing();
    await writeRaw(factory, "test", { "k/g1/1": bytes(1, 2, 3), "o/g1/x": bytes(4), "not-a-row": "text" });
    const opened = await openIndexedDbStorage(sealing, "test", factory);
    expect(opened.unreadable).toBe(0);
    expect(opened.keys("")).toEqual(["k/g1/1", "o/g1/x"]);
    expect(opened.get("k/g1/1")).toEqual(bytes(1, 2, 3));
    await opened.flushed();
    opened.close();
    const kept = await raw(factory, "test");
    expect(isSealed(kept.get("k/g1/1"))).toBe(true);
    expect(isSealed(kept.get("o/g1/x"))).toBe(true);
    const again = await openIndexedDbStorage(sealing, "test", factory);
    expect(again.get("k/g1/1")).toEqual(bytes(1, 2, 3));
    expect(again.get("o/g1/x")).toEqual(bytes(4));
    again.close();
  });

  it("is erased: every row is gone and the database with it", async () => {
    const factory = new IDBFactory();
    const sealing = await newSealing();
    const kept = await openIndexedDbStorage(sealing, "test", factory);
    kept.put("k/g1/1", bytes(1, 2, 3));
    kept.put("o/g1/x", bytes(4));
    await kept.flushed();
    kept.close();
    expect((await factory.databases()).map((d) => d.name)).toEqual(["test"]);

    await eraseIndexedDbStorage("test", factory);
    expect(await factory.databases()).toEqual([]);
    const after = await openIndexedDbStorage(sealing, "test", factory);
    expect(after.keys("")).toEqual([]);
    after.close();
  });

  it("is erased under a connection that stays open: the rows are gone at once, the database when that connection closes", async () => {
    const factory = new IDBFactory();
    const sealing = await newSealing();
    const kept = await openIndexedDbStorage(sealing, "test", factory);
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
    const sealing = await newSealing();
    const open = await openIndexedDbStorage(sealing, "test", factory);
    open.put("k/g1/1", bytes(1));
    await open.flushed();
    // Not closed here: the erasing asks, and the connection goes.
    await eraseIndexedDbStorage("test", factory);
    expect(await factory.databases()).toEqual([]);
  });

  it("keeps databases apart by name", async () => {
    const factory = new IDBFactory();
    const sealing = await newSealing();
    const a = await openIndexedDbStorage(sealing, "a", factory);
    a.put("x", bytes(1));
    await a.flushed();
    const b = await openIndexedDbStorage(sealing, "b", factory);
    expect(b.keys("")).toEqual([]);
    a.close();
    b.close();
  });
});
