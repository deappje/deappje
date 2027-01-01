import type { CoreModule } from "../load";
import { isSealed, isSealingKey, newSealingKey, type Sealed, type Sealing } from "./sealed";
import { eraseDatabase, openDatabase } from "./storage";
import { webRandom } from "./random";

const SECRET_DB = "deappje-device";
const SECRET_STORE = "device";
const SECRET_KEY = "x25519-secret";
const SEALING_KEY = "sealing-key";

/**
 * The device key is the core's `SoftwareDeviceKey`, X25519 over 32 secret
 * bytes the shell keeps. A non-extractable WebCrypto key is what the
 * design asks for, but the core's `DeviceKey` seam is synchronous and
 * `crypto.subtle.deriveBits` only answers a Promise, so until that seam
 * can wait, the secret is held in software: in memory for the session, or
 * in IndexedDB when the browser is remembered, sealed there under a key
 * that is a non-extractable WebCrypto key (`sealed.ts`). While the app is
 * open the secret is in its memory either way.
 */
export type DeviceKeyKind = "software-memory" | "software-indexeddb";

/** A fresh 32-byte secret. */
export function newDeviceSecret(): Uint8Array {
  return webRandom.randomBytes();
}

/** The value under `name`, and with `absent` what is put there, in the same transaction, when nothing is: two tabs opening at once agree on one. */
async function keptOr(db: IDBDatabase, name: string, absent?: unknown): Promise<unknown> {
  const tx = db.transaction(SECRET_STORE, absent === undefined ? "readonly" : "readwrite");
  const store = tx.objectStore(SECRET_STORE);
  return new Promise<unknown>((resolve, reject) => {
    let value: unknown;
    const read = store.get(name);
    read.onsuccess = () => {
      value = read.result;
      if (value === undefined && absent !== undefined) {
        store.put(absent, name);
        value = absent;
      }
    };
    tx.oncomplete = () => resolve(value);
    tx.onerror = () => reject(tx.error ?? new Error("IndexedDB transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("IndexedDB transaction aborted"));
  });
}

async function keep(db: IDBDatabase, name: string, value: unknown): Promise<void> {
  const tx = db.transaction(SECRET_STORE, "readwrite");
  tx.objectStore(SECRET_STORE).put(value, name);
  await new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error ?? new Error("IndexedDB transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("IndexedDB transaction aborted"));
  });
}

/**
 * This browser's sealing key, made on first use and kept in IndexedDB as
 * a CryptoKey that cannot be exported. A kept value that is no such key
 * (a profile moved to where the browser cannot read its keys) is replaced:
 * what was sealed under the old one then no longer opens, and the browser
 * starts as a new device (`rememberedDeviceSecret`).
 */
export async function sealingKey(factory: IDBFactory = indexedDB, subtle: SubtleCrypto = crypto.subtle): Promise<CryptoKey> {
  const fresh = await newSealingKey(subtle);
  const db = await openDatabase(SECRET_DB, SECRET_STORE, factory);
  try {
    const kept = await keptOr(db, SEALING_KEY, fresh);
    if (isSealingKey(kept)) return kept;
    await keep(db, SEALING_KEY, fresh);
    return fresh;
  } finally {
    db.close();
  }
}

/** The name the device secret is sealed under. */
const SECRET_SEALED_AS = `${SECRET_STORE}/${SECRET_KEY}`;

/**
 * The remembered secret, minted and kept on first use, sealed. `lost` says
 * that a secret was kept here and could not be opened, so this is another
 * one: the device this browser was is gone, and whoever opens the core
 * must not go on under its id. A secret an earlier version kept as plain
 * bytes is the same device, sealed where it lies.
 */
export async function rememberedDeviceSecret(sealing: Sealing, factory: IDBFactory = indexedDB): Promise<{ secret: Uint8Array; lost: boolean }> {
  const fresh = newDeviceSecret();
  const sealedFresh: Sealed = await sealing.seal(SECRET_SEALED_AS, fresh);
  const db = await openDatabase(SECRET_DB, SECRET_STORE, factory);
  try {
    const kept = await keptOr(db, SECRET_KEY, sealedFresh);
    if (kept === sealedFresh) return { secret: fresh, lost: false };
    if (kept instanceof Uint8Array && kept.length === 32) {
      await keep(db, SECRET_KEY, await sealing.seal(SECRET_SEALED_AS, kept));
      return { secret: kept, lost: false };
    }
    if (isSealed(kept)) {
      try {
        const secret = await sealing.open(SECRET_SEALED_AS, kept);
        if (secret.length === 32) return { secret, lost: false };
      } catch {
        // Sealed under a key this browser no longer has: falls through.
      }
    }
    await keep(db, SECRET_KEY, sealedFresh);
    return { secret: fresh, lost: true };
  } finally {
    db.close();
  }
}

/** Forgets the remembered secret, its database with it: the browser is a new device next time. */
export function forgetDeviceSecret(factory: IDBFactory = indexedDB): Promise<void> {
  return eraseDatabase(SECRET_DB, SECRET_STORE, factory);
}

/** The seam over a secret: the core's X25519, the private half in this object. */
export function softwareDeviceKey(core: CoreModule, secret: Uint8Array) {
  return new core.SoftwareDeviceKey(secret);
}

/**
 * Whether this browser could hold the device key as a non-extractable
 * WebCrypto X25519 key, for the day the core's seam can wait on one. Shown
 * on the "This browser" page; decides nothing yet.
 */
export async function hasWebCryptoX25519(subtle: SubtleCrypto | undefined = globalThis.crypto?.subtle): Promise<boolean> {
  if (!subtle) return false;
  try {
    await subtle.generateKey({ name: "X25519" }, false, ["deriveBits"]);
    return true;
  } catch {
    return false;
  }
}
