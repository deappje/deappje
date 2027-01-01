import type { ClockSeam, Core, DeviceKeySeam, RandomSeam, SecretsSeam, StorageSeam, TransportSeam } from "../wasm/deappje_core.js";
import type { CoreModule } from "./load";
import { systemClock } from "./seams/clock";
import { type DeviceKeyKind, forgetDeviceSecret, newDeviceSecret, rememberedDeviceSecret, sealingKey, softwareDeviceKey } from "./seams/deviceKey";
import { sealingWith } from "./seams/sealed";
import { webRandom } from "./seams/random";
import { memorySecrets, SECRET_PREFIX, storedSecrets } from "./seams/secrets";
import { eraseIndexedDbStorage, memoryStorage, openIndexedDbStorage, type PersistentStorage } from "./seams/storage";
import { fetchTransport } from "./seams/transport";

/** The core with the seams it was opened over, as the app holds it. */
export interface Client {
  /** The core, guarded: a call after `dispose` fails with `ClientClosed` and never reaches the wasm. */
  core: Core;
  /** Whether the key and the store outlive the tab. */
  remember: boolean;
  deviceKey: DeviceKeyKind;
  storage: "indexeddb" | "memory";
  /** Waits for every write so far to be durable. */
  flush(): Promise<void>;
  /**
   * Closes the client: no call starts after this, the calls in flight
   * finish over their seams, and then the core is freed and the database
   * closed. A screen may still be mounted when this is called.
   */
  dispose(): void;
  /** Whether `dispose` was called. */
  readonly closed: boolean;
  /**
   * Resolves once the core is freed and its database closed behind its
   * last write: after `dispose`, when the last call in flight has settled.
   * What the browser kept can be erased from then on (`forgetBrowser`).
   */
  freed(): Promise<void>;
}

/** What a call on a disposed client fails with: the screen it came from is on its way out, so nobody shows it. */
export class ClientClosed extends Error {
  constructor() {
    super("this browser's core was closed");
    this.name = "ClientClosed";
  }
}

export function isClientClosed(e: unknown): e is ClientClosed {
  return e instanceof ClientClosed;
}

// The methods of the core that answer at once; every other one answers a
// Promise (core/src/wasm.rs). The type makes a new synchronous export of
// the core a type error here until it is named.
type Synchronous = { [K in keyof Core]: Core[K] extends (...args: never[]) => infer R ? (R extends Promise<unknown> ? never : K) : never }[keyof Core];
const SYNCHRONOUS: Record<Exclude<Synchronous, "free" | typeof Symbol.dispose>, true> = { groupProfileId: true, memberProfileId: true, generalPoolId: true };

/**
 * The core behind a guard that knows its calls. wasm-bindgen's `free()`
 * takes the object from under a call in flight (the pending call then
 * fails over seams that are gone), and a call on a freed object throws
 * "null pointer passed to rust" out of a microtask, where no caller can
 * catch it, and never settles its Promise. So the wasm object is freed
 * only when nothing is in flight, and a call after `close` is refused
 * here: a rejected Promise, or a throw from the three id derivations.
 */
function guard(core: Core, release: () => Promise<void>): { core: Core; close(): void; closed(): boolean; freed: Promise<void> } {
  let closed = false;
  let inFlight = 0;
  let free: () => void = () => {};
  const freed = new Promise<void>((resolve) => {
    free = () => {
      core.free();
      // Freed when the store is closed too, whether or not its last write landed.
      void release().then(resolve, () => resolve());
    };
  });
  const settled = () => {
    inFlight -= 1;
    if (closed && inFlight === 0) free();
  };
  const close = () => {
    if (closed) return;
    closed = true;
    if (inFlight === 0) free();
  };
  const guarded = new Proxy(core, {
    get(target, name) {
      const member: unknown = Reflect.get(target, name, target);
      if (typeof member !== "function") return member;
      // Freeing is the guard's: whoever asks the core itself closes the client.
      if (name === "free" || name === Symbol.dispose) return close;
      return (...args: unknown[]) => {
        if (closed) {
          if (name in SYNCHRONOUS) throw new ClientClosed();
          const refused = Promise.reject(new ClientClosed());
          // Refused is refused: a caller that drops the Promise leaves no unhandled rejection.
          refused.catch(() => {});
          return refused;
        }
        const result: unknown = member.apply(target, args);
        if (result instanceof Promise) {
          inFlight += 1;
          result.then(settled, settled);
        }
        return result;
      };
    },
  });
  return { core: guarded, close, closed: () => closed, freed };
}

/** The six seams the core is opened over, and the origin it talks to. */
export interface Seams {
  transport: TransportSeam;
  storage: StorageSeam;
  secrets: SecretsSeam;
  deviceKey: DeviceKeySeam;
  random: RandomSeam;
  clock: ClockSeam;
  origin: string;
}

/** The persistent store's handle, when the key and the store outlive the tab. */
export type Kept = Pick<PersistentStorage, "flushed" | "close">;

/**
 * The core over the given seams: how every client is made, the browser's
 * (`openClient`) and a test's over the wasm `ModelServer` alike. With
 * `kept`, the store is the persistent one it names and the client waits
 * for its writes on `flush`; without, everything lives for the session.
 */
export function clientOver(module: CoreModule, seams: Seams, kept?: Kept): Client {
  // The database closes behind the last write of the last call.
  const guarded = guard(new module.Core(seams.transport, seams.storage, seams.secrets, seams.deviceKey, seams.random, seams.clock, seams.origin), async () => {
    await kept?.flushed();
    kept?.close();
  });
  return {
    core: guarded.core,
    remember: kept !== undefined,
    deviceKey: kept ? "software-indexeddb" : "software-memory",
    storage: kept ? "indexeddb" : "memory",
    flush: () => kept?.flushed() ?? Promise.resolve(),
    dispose: guarded.close,
    get closed() {
      return guarded.closed();
    },
    freed: () => guarded.freed,
  };
}

/**
 * Opens the core as this browser: against the deployment's origin, over
 * `fetch`, the platform's entropy and clock, and, when the browser is
 * remembered, a device key and a store that come back next time; otherwise
 * both live for the session only.
 */
export async function openClient(module: CoreModule, { remember, origin }: { remember: boolean; origin: string }): Promise<Client> {
  const transport = fetchTransport(origin);
  // Nothing is kept unsealed: where the page has no WebCrypto (it is not served over https), the browser is one for the session.
  if (!remember || !globalThis.crypto?.subtle) {
    return clientOver(module, { transport, storage: memoryStorage(), secrets: memorySecrets(), deviceKey: softwareDeviceKey(module, newDeviceSecret()), random: webRandom, clock: systemClock, origin });
  }
  const { storage, secret } = await openKept();
  return clientOver(module, { transport, storage, secrets: storedSecrets(localStorage), deviceKey: softwareDeviceKey(module, secret), random: webRandom, clock: systemClock, origin }, storage);
}

/**
 * What a remembered browser keeps in IndexedDB, opened: the sealing key,
 * and under it the core's store and the device secret, each made on first
 * use. When the secret that was kept no longer opens (the browser lost
 * its sealing key), nothing sealed under it does: the browser is a new
 * device with an empty store, and the id the core kept for the old one in
 * `strings` is dropped with it, so the new key is never offered under the
 * old device's id.
 */
export async function openKept({ factory = indexedDB, strings = localStorage, subtle = crypto.subtle }: { factory?: IDBFactory; strings?: Pick<Storage, "removeItem">; subtle?: SubtleCrypto } = {}): Promise<{ storage: PersistentStorage; secret: Uint8Array }> {
  const sealing = sealingWith(await sealingKey(factory, subtle), subtle);
  const [storage, { secret, lost }] = await Promise.all([openIndexedDbStorage(sealing, undefined, factory), rememberedDeviceSecret(sealing, factory)]);
  if (lost) strings.removeItem(`${SECRET_PREFIX}device_id`);
  return { storage, secret };
}

/** Everything the app keeps in `localStorage` is under this. */
const KEPT_STRINGS = "deappje.";

/**
 * Forgets this browser: erases what "Remember this browser" kept. The
 * device secret and the sealing key first, after which nothing that is
 * left can be opened, then the core's store (every row and every group
 * key), then what the app kept in `localStorage`: the core's secrets (the
 * device id, who last signed in), the choice to be remembered and the
 * preferences, which name groups. After it the browser is a new device
 * that holds nothing. The client that was open over them must be freed
 * first (`Client.freed`), or its last writes land after the erasing. It
 * does not take the device out of the person's devices: that is the
 * server's, asked through the core while the person is still signed in.
 */
export async function forgetBrowser({ factory = indexedDB, strings = localStorage }: { factory?: IDBFactory; strings?: Pick<Storage, "length" | "key" | "removeItem"> } = {}): Promise<void> {
  await forgetDeviceSecret(factory);
  await eraseIndexedDbStorage(undefined, factory);
  const names: string[] = [];
  for (let i = 0; i < strings.length; i++) {
    const name = strings.key(i);
    if (name?.startsWith(KEPT_STRINGS)) names.push(name);
  }
  for (const name of names) strings.removeItem(name);
}
