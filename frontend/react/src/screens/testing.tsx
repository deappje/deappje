import { act, cleanup, configure, render } from "@testing-library/react";
import type { ReactNode } from "react";
import { Screens, Shell } from "../App";
import type { Client } from "../core";
import type { Browser } from "../core/testing";
import type { Raster } from "../media/image";
import { type Download, DownloadContext, RasterContext } from "../media/platform";
import { testRaster } from "../media/testing";
import { navigate } from "../router";
import { Notices } from "./Notices";
import { type SyncState, useSync } from "../sync";

// What the screen scenarios share (docs/01-deappje/03-testing.md,
// "Screens"): the React screens under jsdom, each over a real client on
// the wasm ModelServer, inside the app's Shell with the app's own sync
// hook and, for a whole screen, the app's own routes.

// How long a scenario waits for the screen to show something: a second is
// the library's choice for an idle machine, and a busy one is many times
// slower. Waiting longer costs a passing scenario nothing.
configure({ asyncUtilTimeout: 30_000 });

/** A screen as the app frames it: the Shell, the sync hook, the screen drawn from its state. */
export function Screen({ client, children }: { client: Client; children: (sync: SyncState) => ReactNode }) {
  const sync = useSync(client, true, 60_000);
  return (
    <Shell signedIn onLink={() => {}} syncing={sync.syncing} syncError={sync.error} offline={sync.offline} notices={<Notices client={client} sync={sync} />}>
      {children(sync)}
    </Shell>
  );
}

/**
 * The signed-in app of a browser, opened at a path: the screen the app's
 * own routes give it. A picked image is decoded by `raster`, the tests'
 * model of the canvas jsdom does not have, and a file the screen hands
 * over lands in `downloads`.
 */
export function open(b: Browser, path: string, raster: Raster = testRaster()) {
  window.history.replaceState(null, "", path);
  return render(
    <RasterContext.Provider value={raster}>
      <DownloadContext.Provider value={(file) => void downloads.push(file)}>
        <Screen client={b.client}>{(sync) => <Screens client={b.client} identity={{ id: b.userId }} sync={sync} remember={false} onRemember={() => {}} onSignOut={() => {}} onSignedOut={() => {}} />}</Screen>
      </DownloadContext.Provider>
    </RasterContext.Provider>,
  );
}

/** What the screens handed to the person as a file, in order: jsdom downloads nothing, so the scenarios look here. */
export const downloads: Download[] = [];

/** A link of the app followed: the path changes, the page does not reload. */
export function go(path: string) {
  act(() => navigate(path));
}

/** The browser came to the front: the shell's wake-up. */
export function focus() {
  act(() => {
    window.dispatchEvent(new Event("focus"));
  });
}

/** The sync indicator in the top bar. */
export const indicator = () => document.querySelector("span.sync")!;

/** After every scenario: the screen unmounted, the path and this browser's preferences as a fresh tab has them. */
export function leave() {
  cleanup();
  window.history.replaceState(null, "", "/");
  localStorage.clear();
  downloads.length = 0;
}

/** A one-pixel PNG: an image a thumbnail can be. */
export const PNG = Uint8Array.from(atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="), (c) => c.charCodeAt(0));
