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

/** The types a fetched file is shown as in the browser: pictures and PDFs. Anything else is a file to save, whatever it says it is. */
const SHOWN = new Set(["image/jpeg", "image/png", "image/gif", "image/webp", "application/pdf"]);

/**
 * The type a fetched file is given to the browser as: what its reference
 * says, when that is a picture or a PDF; what its first bytes say, when
 * the reference says nothing; and otherwise plain bytes, so a file a
 * member labelled as a page is saved and never run.
 */
export function shownType(mediaType: string | undefined, bytes: ArrayLike<number>): string {
  if (mediaType && SHOWN.has(mediaType)) return mediaType;
  if (!mediaType) {
    if (bytes[0] === 0x25 && bytes[1] === 0x50 && bytes[2] === 0x44 && bytes[3] === 0x46) return "application/pdf";
    return imageType(bytes);
  }
  return "application/octet-stream";
}
