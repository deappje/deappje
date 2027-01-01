import { IDBFactory } from "fake-indexeddb";
import { describe, expect, it } from "vitest";
import { hex, loadCoreForTests, toHex } from "../testing";
import { forgetDeviceSecret, hasWebCryptoX25519, newDeviceSecret, rememberedDeviceSecret, sealingKey, softwareDeviceKey } from "./deviceKey";
import { isSealed, sealingWith } from "./sealed";
import { openDatabase } from "./storage";

// RFC 7748, section 6.1: Alice and Bob.
const ALICE_SECRET = "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a";
const ALICE_PUBLIC = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a";
const BOB_SECRET = "5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb";
const BOB_PUBLIC = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f";
const SHARED = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742";

describe("the software device key", () => {
  it("is X25519: the RFC 7748 vector, both ways", async () => {
    const core = await loadCoreForTests();
    const alice = softwareDeviceKey(core, hex(ALICE_SECRET));
    const bob = softwareDeviceKey(core, hex(BOB_SECRET));
    expect(toHex(alice.publicKeyBytes())).toBe(ALICE_PUBLIC);
    expect(toHex(bob.publicKeyBytes())).toBe(BOB_PUBLIC);
    expect(toHex(alice.dhBytes(bob.publicKeyBytes()))).toBe(SHARED);
    expect(toHex(bob.dhBytes(alice.publicKeyBytes()))).toBe(SHARED);
    expect(() => softwareDeviceKey(core, hex("00"))).toThrow(/32 bytes/);
    expect(() => alice.dhBytes(hex("00"))).toThrow(/32 bytes/);
  });

  it("agrees with WebCrypto's X25519 on the same vector", async () => {
    // Node's WebCrypto has X25519, as the browsers do: the key the design
    // asks for exists; only the core's synchronous seam keeps it out.
    expect(await hasWebCryptoX25519()).toBe(true);
    const core = await loadCoreForTests();
    const bob = softwareDeviceKey(core, hex(BOB_SECRET));
    const alicePrivate = await crypto.subtle.importKey("pkcs8", pkcs8(hex(ALICE_SECRET)), { name: "X25519" }, false, ["deriveBits"]);
    const bobPublic = await crypto.subtle.importKey("raw", new Uint8Array(bob.publicKeyBytes()), { name: "X25519" }, false, []);
    const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "X25519", public: bobPublic }, alicePrivate, 256));
    expect(toHex(shared)).toBe(SHARED);
  });

  it("mints a 32-byte secret and remembers it in IndexedDB until forgotten", async () => {
    expect(newDeviceSecret()).toHaveLength(32);
    const factory = new IDBFactory();
    const sealing = sealingWith(await sealingKey(factory));
    const first = await rememberedDeviceSecret(sealing, factory);
    expect(first.secret).toHaveLength(32);
    expect(first.lost).toBe(false);
    expect(await rememberedDeviceSecret(sealing, factory)).toEqual(first);
    // Forgotten, its database is gone from the profile, the sealing key with it, and the next secret is another one.
    await forgetDeviceSecret(factory);
    expect(await factory.databases()).toEqual([]);
    const next = await rememberedDeviceSecret(sealingWith(await sealingKey(factory)), factory);
    expect(next.secret).not.toEqual(first.secret);
    // Nothing was kept, so nothing was lost: this is a first use.
    expect(next.lost).toBe(false);
  });

  it("keeps the secret sealed under a key that cannot be exported, the same key at every open", async () => {
    const factory = new IDBFactory();
    const key = await sealingKey(factory);
    expect(key.extractable).toBe(false);
    expect(key.algorithm).toMatchObject({ name: "AES-GCM", length: 256 });
    expect([...key.usages].sort()).toEqual(["decrypt", "encrypt"]);
    for (const format of ["raw", "jwk"] as const) await expect(crypto.subtle.exportKey(format, key)).rejects.toThrow();
    const { secret } = await rememberedDeviceSecret(sealingWith(key), factory);

    // What IndexedDB holds: the key as a CryptoKey, still not exportable, and the secret as ciphertext.
    const kept = await device(factory);
    expect([...kept.keys()].sort()).toEqual(["sealing-key", "x25519-secret"]);
    const keptKey = kept.get("sealing-key") as CryptoKey;
    expect(keptKey.extractable).toBe(false);
    await expect(crypto.subtle.exportKey("raw", keptKey)).rejects.toThrow();
    const sealed = kept.get("x25519-secret");
    expect(sealed).not.toBeInstanceOf(Uint8Array);
    expect(isSealed(sealed)).toBe(true);
    if (!isSealed(sealed)) throw new Error("not sealed");
    expect(sealed.sealed.byteLength).toBe(32 + 16);
    expect(toHex(new Uint8Array(sealed.sealed))).not.toContain(toHex(secret.slice(0, 8)));

    // Opened again, as the next visit does: the same key, the same device.
    const again = await sealingKey(factory);
    expect(await rememberedDeviceSecret(sealingWith(again), factory)).toEqual({ secret, lost: false });
  });

  it("a secret an earlier version kept as plain bytes is the same device, sealed where it lies", async () => {
    const factory = new IDBFactory();
    const plain = hex(ALICE_SECRET);
    await put(factory, "x25519-secret", plain);
    const sealing = sealingWith(await sealingKey(factory));
    expect(await rememberedDeviceSecret(sealing, factory)).toEqual({ secret: plain, lost: false });
    expect(isSealed((await device(factory)).get("x25519-secret"))).toBe(true);
    expect(await rememberedDeviceSecret(sealing, factory)).toEqual({ secret: plain, lost: false });
  });

  it("a browser that lost its sealing key is a new device, and says the old one is lost", async () => {
    const factory = new IDBFactory();
    const first = await rememberedDeviceSecret(sealingWith(await sealingKey(factory)), factory);
    // The key is gone or unreadable (a profile restored where the browser cannot read its keys): another is made.
    await put(factory, "sealing-key", "not a key");
    const next = await rememberedDeviceSecret(sealingWith(await sealingKey(factory)), factory);
    expect(next.lost).toBe(true);
    expect(next.secret).not.toEqual(first.secret);
    // From then on it is the device it became.
    expect(await rememberedDeviceSecret(sealingWith(await sealingKey(factory)), factory)).toEqual({ secret: next.secret, lost: false });
  });
});

/** What the device's database holds, as IndexedDB has it, by name. */
async function device(factory: IDBFactory): Promise<Map<string, unknown>> {
  const db = await openDatabase("deappje-device", "device", factory);
  const store = db.transaction("device", "readonly").objectStore("device");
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

/** Puts a value into the device's database as it is. */
async function put(factory: IDBFactory, name: string, value: unknown): Promise<void> {
  const db = await openDatabase("deappje-device", "device", factory);
  const tx = db.transaction("device", "readwrite");
  tx.objectStore("device").put(value, name);
  await new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
  db.close();
}

/** A raw X25519 private key as PKCS#8 (RFC 8410): the fixed prefix and the 32 bytes. */
function pkcs8(secret: Uint8Array): Uint8Array<ArrayBuffer> {
  const prefix = hex("302e020100300506032b656e04220420");
  const out = new Uint8Array(prefix.length + secret.length);
  out.set(prefix);
  out.set(secret, prefix.length);
  return out;
}
