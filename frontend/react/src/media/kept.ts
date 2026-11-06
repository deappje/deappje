import type { Core } from "../wasm/deappje_core.js";
import type { FileRef } from "../core/objects";

// The files this browser holds the bytes of while the tab lives: what it
// attached and what it fetched. The bucket lets a file go after a while;
// a holder of its bytes puts it back when someone asks (`files_wanted`,
// `supplyFile`), and this is where the browser looks whether it is one.
// Per core, so a browser reopened as another device starts with none.

const MOST_BYTES = 64 * 1024 * 1024;
const held = new WeakMap<Core, Map<string, Uint8Array>>();

function name(groupId: string, objectId: string, file: FileRef): string {
  return `${groupId}/${objectId}/${file.slot}/${file.sha256.join(".")}`;
}

/** Keeps a file's bytes; the oldest go first when there are too many. */
export function keepFile(core: Core, groupId: string, objectId: string, file: FileRef, bytes: Uint8Array): void {
  const files = held.get(core) ?? new Map<string, Uint8Array>();
  held.set(core, files);
  files.delete(name(groupId, objectId, file));
  files.set(name(groupId, objectId, file), bytes);
  let total = 0;
  for (const kept of files.values()) total += kept.length;
  for (const [key, kept] of files) {
    if (total <= MOST_BYTES || files.size === 1) break;
    files.delete(key);
    total -= kept.length;
  }
}

/** The bytes of a file this browser still holds, if it does. */
export function keptFile(core: Core, groupId: string, objectId: string, file: FileRef): Uint8Array | undefined {
  return held.get(core)?.get(name(groupId, objectId, file));
}
