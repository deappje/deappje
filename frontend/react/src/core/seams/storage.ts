import type { StorageSeam } from "../../wasm/deappje_core.js";
import { isSealed, type Sealing } from "./sealed";

/** The seam plus what the browser adds: waiting for the writes to land. */
export interface PersistentStorage extends StorageSeam {
  /** Resolves once every write so far is durable (or has failed). */
  flushed(): Promise<void>;
  /** Closes the database; the seam keeps answering from memory. */
  close(): void;
}

/**
 * Every blob in a Map, keys ordered: the core reads the whole store at
 * open and writes through on every change, so this is the one shape every
 * backend has, and the test's storage.
 */
export function memoryStorage(): StorageSeam & { readonly size: number } {
  const blobs = new Map<string, Uint8Array>();
  return {
    get size() {
      return blobs.size;
    },
    get: (key) => blobs.get(key),
    put: (key, value) => {
      blobs.set(key, value);
    },
    delete: (key) => {
      blobs.delete(key);
    },
    keys: (prefix) =>
      [...blobs.keys()]
        .filter((k) => k.startsWith(prefix))
        .sort(),
  };
}

const STORE = "blobs";

function request<T>(r: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error ?? new Error("IndexedDB request failed"));
  });
}

function complete(tx: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error ?? new Error("IndexedDB transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("IndexedDB transaction aborted"));
  });
}

/** Opens (or creates) a database with one object store, `store`. */
export async function openDatabase(name: string, store: string, factory: IDBFactory = indexedDB): Promise<IDBDatabase> {
  const open = factory.open(name, 1);
  open.onupgradeneeded = () => {
    if (!open.result.objectStoreNames.contains(store)) open.result.createObjectStore(store);
  };
  const db = await request(open);
  // Another tab that erases the database (`eraseDatabase`) is not kept waiting by this one.
  db.onversionchange = () => db.close();
  return db;
}

/**
 * Erases a database: what a remembered browser kept is gone from the
 * profile. The store is emptied first, in a transaction of its own, and
 * the database deleted after: deleting waits for every other connection
 * to close (another tab that has not heard yet), and what was emptied is
 * gone whether or not it gets that far.
 */
export async function eraseDatabase(name: string, store: string, factory: IDBFactory = indexedDB): Promise<void> {
  const db = await openDatabase(name, store, factory);
  try {
    const tx = db.transaction(store, "readwrite");
    tx.objectStore(store).clear();
    await complete(tx);
  } finally {
    db.close();
  }
  await new Promise<void>((resolve, reject) => {
    const gone = factory.deleteDatabase(name);
    gone.onsuccess = () => resolve();
    gone.onblocked = () => resolve();
    gone.onerror = () => reject(gone.error ?? new Error("IndexedDB could not delete the database"));
  });
}

/** The database the core's store is kept in when the browser is remembered. */
export const STORE_DB = "deappje";

/** The name a row of the store is sealed under: a row put under another key does not open. */
const sealedAs = (key: string) => `${STORE}/${key}`;

/**
 * The store in IndexedDB. The seam is synchronous and IndexedDB is not, so
 * everything is read into memory here, before the core opens, and every
 * `put` and `delete` answers at once and lands in the database behind it,
 * in order. A crash between the two loses that one write; the core's next
 * sync repairs the rows and keeps the outbox entries that did land.
 *
 * Every row is sealed (`sealed.ts`) on its way in and opened once, here:
 * the group keys the core writes under `k/` are in IndexedDB as
 * ciphertext, like every other row. The rows' names are not sealed: they
 * hold the ids of groups and objects, which the server knows too. A row
 * an earlier version wrote as plain bytes is read as it is and sealed in
 * place. A row that does not open (another key, a damaged value) is not
 * the core's to read: it is dropped, counted in `unreadable`, and deleted.
 *
 * OPFS is not used yet: on the main thread it is as asynchronous as this,
 * and its synchronous access handles exist only in a worker, which is
 * where this store moves when the core does.
 */
export async function openIndexedDbStorage(sealing: Sealing, name = STORE_DB, factory: IDBFactory = indexedDB): Promise<PersistentStorage & { readonly unreadable: number }> {
  const db = await openDatabase(name, STORE, factory);
  const memory = memoryStorage();
  const tx = db.transaction(STORE, "readonly");
  const [keys, values] = await Promise.all([request(tx.objectStore(STORE).getAllKeys()), request(tx.objectStore(STORE).getAll())]);
  // The writes, one after the other; a failed one is reported and the
  // chain goes on, so one bad write cannot stop every later one. A value
  // is sealed before its transaction opens: a transaction does not wait.
  let tail: Promise<void> = Promise.resolve();
  const enqueue = (write: () => Promise<(store: IDBObjectStore) => void>) => {
    tail = tail.then(async () => {
      try {
        const apply = await write();
        const tx = db.transaction(STORE, "readwrite");
        apply(tx.objectStore(STORE));
        await complete(tx);
      } catch (e) {
        console.error("deappje: a write to IndexedDB failed", e);
      }
    });
  };
  const put = (key: string, value: Uint8Array) =>
    enqueue(async () => {
      const sealed = await sealing.seal(sealedAs(key), value);
      return (store) => store.put(sealed, key);
    });
  const remove = (key: string) => enqueue(async () => (store) => store.delete(key));

  let unreadable = 0;
  await Promise.all(
    keys.map(async (key, i) => {
      if (typeof key !== "string") return;
      const value: unknown = values[i];
      if (value instanceof Uint8Array) {
        // Written before rows were sealed: kept, and sealed where it lies.
        memory.put(key, value);
        put(key, value);
      } else if (isSealed(value)) {
        try {
          memory.put(key, await sealing.open(sealedAs(key), value));
        } catch {
          unreadable += 1;
          remove(key);
        }
      }
    }),
  );
  if (unreadable > 0) console.error(`deappje: ${unreadable} row(s) of this browser's store could not be opened and were dropped`);
  return {
    unreadable,
    get: (key) => memory.get(key),
    keys: (prefix) => memory.keys(prefix),
    put: (key, value) => {
      memory.put(key, value);
      put(key, value);
    },
    delete: (key) => {
      memory.delete(key);
      remove(key);
    },
    flushed: () => tail,
    close: () => db.close(),
  };
}

/** Erases the store a remembered browser kept: every row, the group keys among them. */
export function eraseIndexedDbStorage(name = STORE_DB, factory: IDBFactory = indexedDB): Promise<void> {
  return eraseDatabase(name, STORE, factory);
}
