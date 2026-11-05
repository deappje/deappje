import type { Core } from "../wasm/deappje_core.js";
import type { ObjectBody } from "../core";
import { body, type Fields, type FileRef } from "../core/objects";
import { prepare, type Quality, type Raster } from "./image";

/**
 * A picked image becomes a photo under `parentId` (a post, an album, a
 * message): resized to the upload quality here, then the object with its
 * thumbnail, the file encrypted and uploaded by the core into the `full`
 * slot, and the reference written into the object. A photo whose upload
 * failed is taken back, so no photo is left without its file.
 */
export async function addPhoto(core: Core, groupId: string, parentId: string, file: Blob, quality: Quality, raster: Raster, caption = ""): Promise<string> {
  const { full, width, height, thumbnail } = await prepare(file, quality, raster);
  const fields: Fields["Photo"] = { width, height, caption, thumbnail: Array.from(thumbnail) };
  const id = await core.createObject(groupId, parentId, body("Photo", fields));
  try {
    const reference = await core.uploadFile(groupId, id, "full", full);
    await core.editObject(groupId, id, body("Photo", { ...fields, full: reference }));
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

/** A picked file as it is, encrypted and uploaded by the core into an object's slot (a ticket share's `file`). */
export async function uploadPicked(core: Core, groupId: string, objectId: string, slot: string, file: Blob): Promise<FileRef> {
  return core.uploadFile(groupId, objectId, slot, new Uint8Array(await file.arrayBuffer()));
}
