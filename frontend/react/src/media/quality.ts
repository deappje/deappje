import { DEFAULT_QUALITY, isQuality, type Quality } from "./image";

// The upload quality is this device's preference, with a group's own on
// top (docs/01-deappje/00-scope.md, "Upload quality per device (and per
// group)"): nothing of it is stored in the group or on the server. Kept in
// localStorage; a browser that refuses it uploads at the default.

const KEY = "deappje.quality";

type Store = Pick<Storage, "getItem" | "setItem" | "removeItem">;

function read(key: string, store: Store): Quality | undefined {
  try {
    const value = store.getItem(key);
    return isQuality(value) ? value : undefined;
  } catch {
    return undefined;
  }
}

function write(key: string, quality: Quality | undefined, store: Store): void {
  try {
    if (quality) store.setItem(key, quality);
    else store.removeItem(key);
  } catch {
    // The preference is not kept; the default applies.
  }
}

/** This device's upload quality for every group that has none of its own. */
export function deviceQuality(store: Store = localStorage): Quality {
  return read(KEY, store) ?? DEFAULT_QUALITY;
}

export function setDeviceQuality(quality: Quality, store: Store = localStorage): void {
  write(KEY, quality, store);
}

/** The quality chosen for one group on this device, if one was. */
export function groupQuality(groupId: string, store: Store = localStorage): Quality | undefined {
  return read(`${KEY}.${groupId}`, store);
}

/** Chooses a group's quality; `undefined` returns it to the device's. */
export function setGroupQuality(groupId: string, quality: Quality | undefined, store: Store = localStorage): void {
  write(`${KEY}.${groupId}`, quality, store);
}

/** What a photo picked for this group is resized to. */
export function uploadQuality(groupId: string, store: Store = localStorage): Quality {
  return groupQuality(groupId, store) ?? deviceQuality(store);
}
