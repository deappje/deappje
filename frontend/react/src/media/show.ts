// Bytes the core handed over, as something an <img> can show. A thumbnail
// or an avatar lives inside its object's value (at most 64 KiB), so it is
// shown from a data URL; a full-size file is a Blob URL its viewer revokes.

/** What kind of image the bytes are, by their first bytes: the browser's own sniffing, named. */
export function imageType(bytes: ArrayLike<number>): string {
  if (bytes[0] === 0xff && bytes[1] === 0xd8) return "image/jpeg";
  if (bytes[0] === 0x89 && bytes[1] === 0x50) return "image/png";
  if (bytes[0] === 0x47 && bytes[1] === 0x49) return "image/gif";
  if (bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[8] === 0x57 && bytes[9] === 0x45) return "image/webp";
  return "application/octet-stream";
}

/** A data URL of an inline image; nothing for no bytes. */
export function inlineImage(bytes: ArrayLike<number>): string | undefined {
  if (bytes.length === 0) return undefined;
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...Array.prototype.slice.call(bytes, i, i + 0x8000));
  return `data:${imageType(bytes)};base64,${btoa(binary)}`;
}
