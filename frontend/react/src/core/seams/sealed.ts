// What a remembered browser keeps is sealed before it reaches IndexedDB:
// the device secret and every row of the core's store, the group keys
// among them, with AES-256-GCM under a key the browser made itself and
// will not export (`extractable: false`). The key is kept in IndexedDB as
// a CryptoKey, which the browser stores in its own way and hands back as a
// handle; the sealed values are kept beside it as bytes.
//
// What it is for: the values in IndexedDB are no longer the secret and the
// group keys as plain bytes. Reading the databases, through a developer
// tool, an export or a script that copies storage, yields ciphertext and a
// key that cannot be read out. What it is not: a script running in the
// app's own origin can ask the browser to unseal, as the app does, and a
// browser that writes its CryptoKeys into the profile unprotected gives
// them to whoever can read the profile's files and knows their format
// (Chrome and Firefox are understood to write them so; Safari wraps them
// with a key in the Keychain). The key the design asks for, X25519 inside
// WebCrypto and never in the page's memory, waits on the core's
// `DeviceKey` seam (see `deviceKey.ts`).

/** A value as IndexedDB holds it: the nonce and the ciphertext with its tag. */
export interface Sealed {
  v: 1;
  iv: Uint8Array;
  sealed: ArrayBuffer;
}

/** Seals and opens the values kept under a name; the name is authenticated, so a value put under another name does not open. */
export interface Sealing {
  seal(name: string, plain: Uint8Array): Promise<Sealed>;
  open(name: string, kept: Sealed): Promise<Uint8Array>;
}

export function isSealed(value: unknown): value is Sealed {
  if (typeof value !== "object" || value === null) return false;
  const kept = value as Partial<Sealed>;
  return kept.v === 1 && kept.iv instanceof Uint8Array && kept.iv.length === 12 && kept.sealed instanceof ArrayBuffer;
}

const ALGORITHM = "AES-GCM";

/** A new sealing key: AES-256-GCM, for sealing and opening only, never exportable. */
export function newSealingKey(subtle: SubtleCrypto = crypto.subtle): Promise<CryptoKey> {
  return subtle.generateKey({ name: ALGORITHM, length: 256 }, false, ["encrypt", "decrypt"]);
}

/** Whether a value read from IndexedDB is a key this module made: AES-GCM, and not exportable. */
export function isSealingKey(value: unknown): value is CryptoKey {
  if (typeof value !== "object" || value === null) return false;
  const key = value as Partial<CryptoKey>;
  return key.type === "secret" && key.extractable === false && key.algorithm?.name === ALGORITHM && Array.isArray(key.usages) && key.usages.includes("encrypt") && key.usages.includes("decrypt");
}

const encoder = new TextEncoder();

/** What is authenticated beside a value: this format's name and the name the value is kept under. */
function about(name: string): Uint8Array<ArrayBuffer> {
  return encoder.encode(`deappje/sealed/1/${name}`);
}

/** The sealing under a key. Every value gets a nonce of its own, 96 random bits. */
export function sealingWith(key: CryptoKey, subtle: SubtleCrypto = crypto.subtle): Sealing {
  return {
    async seal(name, plain) {
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const sealed = await subtle.encrypt({ name: ALGORITHM, iv, additionalData: about(name) }, key, plain as Uint8Array<ArrayBuffer>);
      return { v: 1, iv, sealed };
    },
    async open(name, kept) {
      return new Uint8Array(await subtle.decrypt({ name: ALGORITHM, iv: kept.iv as Uint8Array<ArrayBuffer>, additionalData: about(name) }, key, kept.sealed));
    },
  };
}
