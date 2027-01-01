import { webcrypto } from "node:crypto";
import { readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { expect } from "vitest";
import type { Core, ModelServer, ObjectBody, ObjectView, PendingRequestView, SecretsSeam } from "../wasm/deappje_core.js";
import { type Client, clientOver, openKept } from "./client";
import { type CoreModule, loadCore } from "./load";
import { softwareDeviceKey } from "./seams/deviceKey";
import { type Http, LOGOUT_FLOW_URL, LOGOUT_URL } from "./session";
import { webRandom } from "./seams/random";
import { memorySecrets, storedSecrets, type StringStore } from "./seams/secrets";
import { memoryStorage } from "./seams/storage";

/**
 * The core for a test under Node: the .wasm read from beside its glue. The
 * path is built from `import.meta.url` as a string, since under jsdom
 * `URL` is jsdom's class, which Node's `readFile` does not take.
 */
export function loadCoreForTests(): Promise<CoreModule> {
  const wasm = join(dirname(fileURLToPath(import.meta.url)), "..", "wasm", "deappje_core_bg.wasm");
  return loadCore(readFile(wasm).then((bytes) => new Uint8Array(bytes)));
}

/** WebCrypto for a test: Node's own, also under jsdom, whose `crypto` has no `subtle`. */
export const SUBTLE = webcrypto.subtle as SubtleCrypto;

/** Bytes from hex. */
export function hex(s: string): Uint8Array {
  return Uint8Array.from(s.match(/../g)!.map((b) => parseInt(b, 16)));
}

/** Hex from bytes. */
export function toHex(bytes: Uint8Array): string {
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// ---- The feature suite's world (docs/01-deappje/03-testing.md, "Feature suites") ----

export const ORIGIN = "https://app.example";
export const USER_A = "00000000-0000-0000-0000-00000000000a";
export const USER_B = "00000000-0000-0000-0000-00000000000b";
export const USER_C = "00000000-0000-0000-0000-00000000000c";

/** The relay's window and the restore grace (`02-relay.md`). */
export const HOUR_MS = 60 * 60 * 1000;
export const WINDOW_MS = 672 * HOUR_MS;
export const RESTORE_GRACE_MS = 30 * 60 * 1000;

/** A clock a test moves. It ticks one millisecond per reading, so two writes never share a time. */
export interface TestClock {
  nowMs(): number;
  advance(ms: number): void;
}

export function testClock(start: number): TestClock {
  let t = start;
  return {
    nowMs: () => (t += 1),
    advance: (ms) => {
      t += ms;
    },
  };
}

/** What a browser keeps: reopening over it is the same device (F03). */
export interface Kept {
  storage: ReturnType<typeof memoryStorage>;
  secrets: SecretsSeam;
  deviceSecret: Uint8Array;
}

/** One browser of the suite: the shell's client over the model server, its seams in view. */
export interface Browser extends Kept {
  client: Client;
  core: Core;
  userId: string;
  clock: TestClock;
  dispose(): void;
}

/** One model server and the browsers over it, sharing one clock: every write in a world is later than the one before. */
export class World {
  readonly server: ModelServer;
  readonly clock = testClock(1_700_000_000_000);
  private n = 0;
  private u = 0;
  private readonly clients: Client[] = [];

  constructor(
    readonly module: CoreModule,
    seed = 1,
  ) {
    this.server = new module.ModelServer(ORIGIN, new Uint8Array(32).fill(seed));
  }

  static async open(seed = 1): Promise<World> {
    return new World(await loadCoreForTests(), seed);
  }

  /**
   * A browser signed in as `userId`: the server knows a token, the core is
   * given it (`setSessionToken`), `restoreSession` yields the identity and
   * the device registers as `web`. Over `kept`, it is a browser reopened:
   * the same storage, secrets and key, the session read back from the
   * secrets. A scenario that needs a part of the server down takes it down
   * on the model server (`setOutageOf`, `setOffline`).
   */
  async browser(userId: string, kept?: Kept): Promise<Browser> {
    const n = ++this.n;
    const { storage, secrets, deviceSecret } = kept ?? { storage: memoryStorage(), secrets: memorySecrets(), deviceSecret: new Uint8Array(32).fill(n) };
    const clock = this.clock;
    const client = clientOver(this.module, { transport: this.server, storage, secrets, deviceKey: softwareDeviceKey(this.module, deviceSecret), random: webRandom, clock, origin: ORIGIN });
    this.clients.push(client);
    const core = client.core;
    if (!kept) {
      const token = `tok-${n}`;
      this.server.signIn(token, userId);
      await core.setSessionToken(token);
    }
    const identity = await core.restoreSession();
    expect(identity?.id).toBe(userId);
    await core.registerDevice("web");
    return { client, core, userId, storage, secrets, deviceSecret, clock, dispose: () => client.dispose() };
  }

  /**
   * A browser opened again over what it kept, without a word to the
   * server: the tab closed and opened, as the app finds it before it knows
   * whether there is a network.
   */
  reopened(b: Browser): Browser {
    const clock = this.clock;
    const client = clientOver(this.module, { transport: this.server, storage: b.storage, secrets: b.secrets, deviceKey: softwareDeviceKey(this.module, b.deviceSecret), random: webRandom, clock, origin: ORIGIN });
    this.clients.push(client);
    return { client, core: client.core, userId: b.userId, storage: b.storage, secrets: b.secrets, deviceSecret: b.deviceSecret, clock, dispose: () => client.dispose() };
  }

  /** A browser signed in as nobody: no token. */
  anonymous(): Browser {
    const n = ++this.n;
    const kept: Kept = { storage: memoryStorage(), secrets: memorySecrets(), deviceSecret: new Uint8Array(32).fill(n) };
    const clock = this.clock;
    const client = clientOver(this.module, { transport: this.server, ...kept, deviceKey: softwareDeviceKey(this.module, kept.deviceSecret), random: webRandom, clock, origin: ORIGIN });
    this.clients.push(client);
    return { client, core: client.core, userId: "", clock, ...kept, dispose: () => client.dispose() };
  }

  /**
   * A remembered browser, as `openClient` makes one: the core's store and
   * the device secret in IndexedDB (`factory`), the core's secrets in
   * `strings` (the browser's `localStorage`). Signed in as `userId` and
   * registered; with no user it is opened as the app finds it, over what
   * it kept, without a word to the server.
   */
  async remembered(factory: IDBFactory, strings: StringStore, userId?: string): Promise<{ client: Client; core: Core; deviceSecret: Uint8Array }> {
    const n = ++this.n;
    const { storage, secret } = await openKept({ factory, strings, subtle: SUBTLE });
    const client = clientOver(this.module, { transport: this.server, storage, secrets: storedSecrets(strings), deviceKey: softwareDeviceKey(this.module, secret), random: webRandom, clock: this.clock, origin: ORIGIN }, storage);
    this.clients.push(client);
    if (userId) {
      const token = `tok-${n}`;
      this.server.signIn(token, userId);
      await client.core.setSessionToken(token);
      expect((await client.core.restoreSession())?.id).toBe(userId);
      await client.core.registerDevice("web");
    }
    return { client, core: client.core, deviceSecret: secret };
  }

  /** Three users nobody else in the world is: A, A's second device signs in as A, B and C are others. */
  users(): { A: string; B: string; C: string } {
    const next = () => `10000000-0000-4000-8000-${(++this.u).toString(16).padStart(12, "0")}`;
    return { A: next(), B: next(), C: next() };
  }

  /** Moves the relay's clock past the window and runs its sweeps. */
  windowPasses(): void {
    this.server.advance(WINDOW_MS + HOUR_MS);
    this.server.sweep();
  }

  /**
   * Closes every browser of the world and frees the server once their
   * calls in flight have settled: a core answers over the server until
   * its last call is done (`Client.dispose`).
   */
  async free(): Promise<void> {
    for (const client of this.clients) client.dispose();
    await Promise.all(this.clients.map((client) => client.freed()));
    this.server.free();
  }
}

export function profile(name: string, description = ""): ObjectBody {
  return { type: "GroupProfile", fields: { name, description, avatar: [], kind: "Group" } };
}

/** A group with its profile, synced: the creator holds it. */
export async function newGroup(a: Browser, name: string): Promise<string> {
  const g = await a.core.createGroup();
  await a.core.createObject(g, undefined, profile(name));
  const report = await a.core.sync();
  expect(report.failures).toEqual([]);
  return g;
}

/** A post by `a`, in the outbox until its next sync. */
export function post(a: Browser, g: string, text: string): Promise<string> {
  return a.core.createObject(g, undefined, { type: "Post", fields: { text } });
}

/** An invite link as shared: the origin and all. */
export async function invite(a: Browser, g: string, role = "member"): Promise<string> {
  const link = await a.core.createInvite(g, role, 0, 0);
  await a.core.sync();
  return ORIGIN + link;
}

/** A tap on a request as the holder's screen showed it. */
export function tap(a: Browser, request: PendingRequestView): Promise<void> {
  return a.core.approveKeyRequest(request.request_id, request.device_id, request.fingerprint, request.invite_verified);
}

/**
 * Holder `a` approves the request of `device`, found by its device id: by a tap when the invite it came through
 * vouches for it (or a parent's key is shared), and by its pairing code when nothing is (`needs_pairing`).
 */
export async function approve(a: Browser, device: Browser): Promise<void> {
  const id = await device.core.deviceId();
  const pending = await a.core.pendingKeyRequests();
  const request = pending.find((r) => r.device_id === id);
  expect(request, `a request from ${id}`).toBeDefined();
  if (request!.needs_pairing) await a.core.approvePairing(await device.core.pairingCode());
  else await tap(a, request!);
}

/** `b` joins `a`'s group through an invite and is approved; afterwards `b` holds the key. */
export async function addMember(a: Browser, b: Browser, g: string, role = "member"): Promise<void> {
  const link = await invite(a, g, role);
  const joined = await b.core.join(link);
  expect(joined.group_id).toBe(g);
  await approve(a, b);
  const report = await b.core.sync();
  expect(report.keys_received).toContain(g);
}

/** `a2`, another device of `a`'s user, asks on its sync and `a` approves it. */
export async function addOwnDevice(a: Browser, a2: Browser, g: string): Promise<void> {
  const asked = await a2.core.sync();
  expect(asked.failures).toEqual([]);
  await approve(a, a2);
  const report = await a2.core.sync();
  expect(report.keys_received).toContain(g);
}

export async function syncAll(...browsers: Browser[]): Promise<void> {
  for (const b of browsers) {
    const report = await b.core.sync();
    expect(report.failures).toEqual([]);
  }
}

/** The fields of an object, typed by the caller. */
export function fields<T>(o: ObjectView | undefined): T {
  expect(o).toBeDefined();
  return o!.body.fields as T;
}

/** The objects of a type, in id order as `listObjects` gives them. */
export async function ofType(b: Browser, g: string, type: ObjectBody["type"]): Promise<ObjectView[]> {
  return (await b.core.listObjects(g)).filter((o) => o.body.type === type);
}

/** The error a promise rejects with. */
export async function failure(p: Promise<unknown>): Promise<Error & { kind?: string; code?: string }> {
  try {
    await p;
  } catch (e) {
    return e as Error & { kind?: string; code?: string };
  }
  throw new Error("the promise resolved");
}

/**
 * Kratos as the shell asks it to end a cookie's session (`session.ts`),
 * answering as Kratos v26.2.0 was seen to: the logout flow is 200 with
 * `logout_url` and `logout_token` and ends nothing, 401 `session_inactive`
 * without a session; the logout with the flow's token is 204 and the
 * session is over, 403 with another token, 401 without a session. A
 * request that sends no cookies has no session. `setDown` takes it away:
 * a status a proxy answers with nobody behind it, or `"offline"`, no
 * answer at all. `asked` is every request, in order.
 */
export function kratosModel(signedIn = true): { http: Http; readonly asked: string[]; readonly signedIn: boolean; setDown(down: number | "offline" | undefined): void } {
  const token = "ory_lo_model";
  const asked: string[] = [];
  let down: number | "offline" | undefined;
  const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
  const inactive = () => json(401, { error: { id: "session_inactive", code: 401, status: "Unauthorized", reason: "No active session was found in this request." } });
  const http: Http = async (input, init) => {
    const url = new URL(String(input), ORIGIN);
    asked.push(`${init?.method ?? "GET"} ${url.pathname}${url.search}`);
    if (down === "offline") throw new TypeError("Failed to fetch");
    if (down !== undefined) return new Response("", { status: down });
    const session = signedIn && init?.credentials === "include";
    if (url.pathname === LOGOUT_FLOW_URL) {
      if (!session) return inactive();
      return json(200, { logout_url: `${ORIGIN}${LOGOUT_URL}?token=${token}`, logout_token: token });
    }
    if (url.pathname === LOGOUT_URL) {
      if (!url.searchParams.get("token")) return json(400, { error: { code: 400, status: "Bad Request", reason: "Please include a token in the URL query." } });
      if (!session) return inactive();
      if (url.searchParams.get("token") !== token) return json(403, { error: { code: 403, status: "Forbidden", reason: "Unable to log out because the logout token in the URL query does not match the session cookie." } });
      signedIn = false;
      return new Response(null, { status: 204 });
    }
    return json(404, { error: { code: 404, status: "Not Found" } });
  };
  return {
    http,
    asked,
    get signedIn() {
      return signedIn;
    },
    setDown: (value) => {
      down = value;
    },
  };
}
