// @vitest-environment jsdom
import { IDBFactory } from "fake-indexeddb";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { App, FORGOTTEN, type Session, sessionOf } from "./App";
import { setRemembered } from "./core";
import { openKept } from "./core/client";
import { addOwnDevice, type Browser, kratosModel, newGroup, post, SUBTLE, World } from "./core/testing";
import { leave } from "./screens/testing";

// Feature suite, the browser's own: "Remember this browser" and what is
// left of it when it is turned off or signed out of
// (docs/01-deappje/03-testing.md, "The browser's own"). The remembered
// browser is opened as the app opens one, its store and device secret in
// IndexedDB (fake-indexeddb) and its secrets in localStorage.

let world: World;
let factory: IDBFactory;
beforeAll(async () => {
  world = await World.open(86);
});
afterAll(() => world?.free());
beforeEach(() => {
  factory = new IDBFactory();
  vi.stubGlobal("indexedDB", factory);
});
afterEach(() => {
  leave();
  vi.unstubAllGlobals();
});

type Remembered = Awaited<ReturnType<World["remembered"]>>;

/** The remembered browser where a helper of the world takes one: the helpers ask its core only. */
const as = (r: Remembered) => r as unknown as Browser;

/** What this browser keeps in localStorage under the app's name. */
const keptStrings = () => Object.keys(localStorage).filter((name) => name.startsWith("deappje."));

/**
 * A's phone `a` with a group, and A's remembered browser `r` holding the
 * group's key: its secret and its store, with the key, in IndexedDB.
 */
async function rememberedDevice(name: string): Promise<{ A: string; a: Browser; r: Remembered; g: string; device: string }> {
  const { A } = world.users();
  const a = await world.browser(A);
  const g = await newGroup(a, name);
  const r = await world.remembered(factory, localStorage, A);
  await addOwnDevice(a, as(r), g);
  await r.client.flush();
  setRemembered(true);
  const device = await r.core.deviceId();
  expect((await a.core.listDevices(g)).map((d) => d.device_id)).toContain(device);
  expect((await factory.databases()).map((d) => d.name).sort()).toEqual(["deappje", "deappje-device"]);
  expect(keptStrings()).toContain("deappje.secret.device_id");
  return { A, a, r, g, device };
}

/** Nothing of a remembered browser is left: no database, nothing under the app's name, and a browser opened over it is another device holding nothing. */
async function nothingKept(r: Remembered) {
  expect(await factory.databases()).toEqual([]);
  expect(keptStrings()).toEqual([]);
  const again = await openKept({ factory, subtle: SUBTLE });
  expect(again.secret).not.toEqual(r.deviceSecret);
  expect(again.storage.keys("")).toEqual([]);
  again.storage.close();
}

describe("remember this browser", () => {
  it("turned off while signed in: the browser sends what it had not sent, takes itself out of the person's devices, erases its secret and its store, and goes on as a new device for the tab", async () => {
    const { A, a, r, g, device } = await rememberedDevice("Forgotten");
    const unsent = await post(as(r), g, "written before the browser forgot");
    const opens: boolean[] = [];
    const open = async (_module: unknown, remember: boolean): Promise<Session> => {
      opens.push(remember);
      return remember ? { client: r.client, identity: { id: A } } : sessionOf((await world.browser(A)).client);
    };
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={open} leave={() => {}} />);
    await screen.findByRole("heading", { name: "This browser" });
    expect(screen.getByRole("checkbox", { name: "Remember this browser" })).toHaveProperty("checked", true);
    expect(screen.getByText(/^Unticking it makes this browser forget: its device key and its copy of your groups are erased here/)).toBeDefined();
    expect(screen.getByText(/kept in this browser's storage/)).toBeDefined();

    fireEvent.click(screen.getByRole("checkbox", { name: "Remember this browser" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe(FORGOTTEN.removed));
    // The app opened again, not remembered: another device, its key in memory.
    expect(opens).toEqual([true, false]);
    await screen.findByText(/in memory for this tab/);
    expect(screen.getByRole("checkbox", { name: "Remember this browser" })).toHaveProperty("checked", false);
    expect(r.client.closed).toBe(true);
    // Gone from the person's devices, and from the browser.
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).not.toContain(device);
    await nothingKept(r);
    // What it had not sent went first.
    await a.core.sync();
    expect((await a.core.readObject(g, unsent))?.body).toEqual({ type: "Post", fields: { text: "written before the browser forgot" } });
    a.dispose();
  });

  it("turned off with the server out of reach: erased all the same, and said to be still listed", async () => {
    const { A, a, r, g, device } = await rememberedDevice("Out of reach");
    const open = async (_module: unknown, remember: boolean): Promise<Session> => (remember ? { client: r.client, identity: { id: A }, fresh: false } : { client: world.anonymous().client, identity: { id: A }, fresh: false });
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={open} leave={() => {}} />);
    await screen.findByRole("heading", { name: "This browser" });
    world.server.setOffline(true);
    fireEvent.click(screen.getByRole("checkbox", { name: "Remember this browser" }));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe(FORGOTTEN.listed));
    world.server.setOffline(false);
    await nothingKept(r);
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).toContain(device);
    cleanup();
    a.dispose();
  });

  it("sign out and forget: the session is ended, the browser is out of the person's devices and nothing of it is left", async () => {
    const { A, a, r, g, device } = await rememberedDevice("Signed out and forgotten");
    const kratos = kratosModel();
    const left: string[] = [];
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={async () => ({ client: r.client, identity: { id: A } })} leave={(url) => void left.push(url)} http={kratos.http} />);
    await screen.findByRole("heading", { name: "This browser" });
    expect(screen.getByText(/^This browser is remembered: signing out keeps its device key and its copy of your groups here/)).toBeDefined();

    // While the sign-in service cannot be asked, nothing is undone or erased.
    kratos.setDown("offline");
    fireEvent.click(screen.getByRole("button", { name: "Sign out and forget this browser" }));
    await screen.findByRole("alert");
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).toContain(device);
    expect((await factory.databases()).length).toBe(2);
    kratos.setDown(undefined);

    fireEvent.click(screen.getByRole("button", { name: "Sign out and forget this browser" }));
    await screen.findByRole("link", { name: "Sign in with Basable" });
    await waitFor(() => expect(left).toEqual(["/"]));
    expect(kratos.signedIn).toBe(false);
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).not.toContain(device);
    await nothingKept(r);
    a.dispose();
  });

  it("sign out alone keeps a remembered browser as it is, for the next sign-in; unticking on the sign-in screen erases it", async () => {
    const { A, a, r, g, device } = await rememberedDevice("Kept for the next sign-in");
    const kratos = kratosModel();
    const open = async (_module: unknown, remember: boolean): Promise<Session> => (remember ? { client: r.client, identity: { id: A } } : { client: world.anonymous().client, identity: undefined });
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={open} leave={() => {}} http={kratos.http} />);
    await screen.findByRole("heading", { name: "This browser" });
    fireEvent.click(screen.getByRole("button", { name: "Sign out" }));
    await screen.findByRole("link", { name: "Sign in with Basable" });
    expect(kratos.signedIn).toBe(false);
    // Still a device of the person's, its secret and its key where they were.
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).toContain(device);
    expect((await factory.databases()).map((d) => d.name).sort()).toEqual(["deappje", "deappje-device"]);
    expect(keptStrings()).toContain("deappje.secret.device_id");

    // On the sign-in screen the choice is still there, and says what unticking does.
    expect(screen.getByRole("checkbox")).toHaveProperty("checked", true);
    expect(screen.getByText("Unticking it erases the device key and the copy of your groups this browser keeps, if it keeps any.")).toBeDefined();
    fireEvent.click(screen.getByRole("checkbox"));
    await waitFor(() => expect(screen.getByRole("status").textContent).toBe(FORGOTTEN.signedOut));
    expect(screen.getByRole("checkbox")).toHaveProperty("checked", false);
    await nothingKept(r);
    // Nobody was signed in to take it out: it is listed until another device does.
    expect((await a.core.listDevices(g)).map((d) => d.device_id)).toContain(device);
    a.dispose();
  });

  it("a deleted account leaves nothing in a remembered browser", async () => {
    const { A, r } = await rememberedDevice("Deleted with the account");
    const kratos = kratosModel();
    const left: string[] = [];
    window.history.replaceState(null, "", "/browser");
    render(<App module={world.module} open={async () => ({ client: r.client, identity: { id: A } })} leave={(url) => void left.push(url)} http={kratos.http} />);
    await screen.findByRole("heading", { name: "This browser" });
    fireEvent.click(screen.getByRole("button", { name: "Delete my account" }));
    fireEvent.click(screen.getByRole("button", { name: "Delete my account for good" }));
    await screen.findByRole("link", { name: "Sign in with Basable" });
    await waitFor(() => expect(left).toEqual(["/"]));
    expect(kratos.signedIn).toBe(false);
    await nothingKept(r);
  });
});
