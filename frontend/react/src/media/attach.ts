import type { Core } from "../wasm/deappje_core.js";
import type { ObjectBody } from "../core";
import { body, type Fields, type FileRef } from "../core/objects";
import { prepare, QUALITIES, type Quality, type Raster } from "./image";
import { keepFile } from "./kept";

/** A file's name as a reference carries it: its last part, no path, nothing a name cannot hold. */
export function fileName(name: string, fallback: string): string {
  const last = name.split(/[\\/]/).pop() ?? "";
  // Printable, and short enough to be a name.
  const clean = [...last].filter((c) => c >= " " && c !== "\u007f").join("").trim().slice(0, 200);
  return clean || fallback;
}

/** A media type as a reference carries it: printable ASCII, or none. */
export function mediaType(type: string): string {
  return /^[\x21-\x7e]{1,100}$/.test(type) ? type : "";
}

/**
 * A picked image becomes a photo under `parentId` (a post, an album, a
 * message): resized to the upload quality here, then the object with its
 * thumbnail, and its file attached through the core (`attachFile`), which
 * needs no network: the next sync uploads it, and until then the photo
 * shows as waiting. The reference carries the file's name and type, so
 * whoever shows it reads them instead of guessing from the bytes. A photo
 * whose file could not be attached is taken back. When the camera wrote
 * when it was taken, the value says it (`taken_at`); otherwise it is unset.
 */
export async function addPhoto(core: Core, groupId: string, parentId: string, file: Blob, quality: Quality, raster: Raster, caption = ""): Promise<string> {
  const { full, width, height, thumbnail, takenAtMs } = await prepare(file, quality, raster);
  const fields: Fields["Photo"] = { width, height, caption, thumbnail: Array.from(thumbnail), ...(takenAtMs === undefined ? {} : { taken_at: takenAtMs }) };
  const id = await core.createObject(groupId, parentId, body("Photo", fields));
  try {
    const picked = file instanceof File ? file.name : "";
    // Resized, it is a JPEG whatever was picked; as picked, it is what the platform says it is.
    const resized = QUALITIES[quality].resize !== undefined;
    const reference: FileRef = {
      ...(await core.attachFile(groupId, id, "full", full)),
      name: resized ? `${fileName(picked, "photo").replace(/\.[^.]*$/, "")}.jpg` : fileName(picked, "photo"),
      media_type: resized ? "image/jpeg" : mediaType(file.type),
    };
    await core.editObject(groupId, id, body("Photo", { ...fields, full: reference }));
    keepFile(core, groupId, id, reference, full);
  } catch (e) {
    await core.deleteObject(groupId, id).catch(() => {});
    throw e;
  }
  return id;
}

/**
 * A post or a message with the images picked for it: the object, then a
 * photo under it for each. When one of them fails the object is taken
 * back with what it had, so the form can be sent again as it stands.
 */
export async function createWithPhotos(core: Core, groupId: string, parentId: string | undefined, value: ObjectBody, files: Blob[], quality: Quality, raster: Raster): Promise<string> {
  const id = await core.createObject(groupId, parentId, value);
  try {
    for (const file of files) await addPhoto(core, groupId, id, file, quality, raster);
  } catch (e) {
    await core.deleteObject(groupId, id).catch(() => {});
    throw e;
  }
  return id;
}

/** A picked file as it is, attached through the core into an object's slot (a ticket share's `file`), with its name and type on the reference. */
export async function attachPicked(core: Core, groupId: string, objectId: string, slot: string, file: Blob): Promise<FileRef> {
  const bytes = new Uint8Array(await file.arrayBuffer());
  const reference: FileRef = { ...(await core.attachFile(groupId, objectId, slot, bytes)), name: fileName(file instanceof File ? file.name : "", "file"), media_type: mediaType(file.type) };
  keepFile(core, groupId, objectId, reference, bytes);
  return reference;
}
