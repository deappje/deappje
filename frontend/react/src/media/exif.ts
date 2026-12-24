// When a picture was taken, as the camera wrote it into the file: EXIF's
// DateTimeOriginal, at the offset OffsetTimeOriginal gives when the file
// has one and in this browser's time zone when it has none. That is how
// the Android shell reads it (ExifInterface in `BitmapCodec.takenAt`), so
// a photo has the same `taken_at` whichever device added it. Read from the
// file as picked, before it is resized: a re-encoded file no longer says.
// JPEG only, which is what cameras write and what a phone's browser hands
// over for a photo; any other file has no `taken_at`.

/** DateTimeOriginal's moment in milliseconds since the epoch; nothing when the file does not say, or says something that is no moment. */
export function takenAt(file: Uint8Array): number | undefined {
  const tiff = exifOf(file);
  if (!tiff) return undefined;
  const tags = exifTags(tiff);
  return tags ? moment(tags.taken, tags.offset) : undefined;
}

const EXIF_HEADER = [0x45, 0x78, 0x69, 0x66, 0, 0]; // "Exif\0\0"

/** The TIFF structure inside a JPEG's APP1 Exif segment, if it has one before its image data. */
function exifOf(jpeg: Uint8Array): DataView | undefined {
  if (jpeg.length < 4 || jpeg[0] !== 0xff || jpeg[1] !== 0xd8) return undefined;
  let at = 2;
  while (at + 4 <= jpeg.length) {
    if (jpeg[at] !== 0xff) return undefined;
    const marker = jpeg[at + 1];
    // A marker may be preceded by fill bytes.
    if (marker === 0xff) {
      at += 1;
      continue;
    }
    // Metadata comes before the scan: from there on there is none to find.
    if (marker === 0xda || marker === 0xd9) return undefined;
    // The markers that stand alone, without a length.
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      at += 2;
      continue;
    }
    const length = (jpeg[at + 2] << 8) | jpeg[at + 3];
    if (length < 2 || at + 2 + length > jpeg.length) return undefined;
    const body = at + 4;
    if (marker === 0xe1 && length >= 2 + EXIF_HEADER.length + 8 && EXIF_HEADER.every((b, i) => jpeg[body + i] === b)) {
      return new DataView(jpeg.buffer, jpeg.byteOffset + body + EXIF_HEADER.length, length - 2 - EXIF_HEADER.length);
    }
    at += 2 + length;
  }
  return undefined;
}

const EXIF_IFD_POINTER = 0x8769;
const DATE_TIME_ORIGINAL = 0x9003;
const OFFSET_TIME_ORIGINAL = 0x9011;
const ASCII = 2;
const LONG = 4;

/** DateTimeOriginal and OffsetTimeOriginal as written, from the Exif IFD that IFD0 points to. */
function exifTags(tiff: DataView): { taken: string; offset: string | undefined } | undefined {
  if (tiff.byteLength < 8) return undefined;
  const order = tiff.getUint16(0);
  if (order !== 0x4949 && order !== 0x4d4d) return undefined;
  const little = order === 0x4949;
  if (tiff.getUint16(2, little) !== 42) return undefined;
  const pointer = entry(tiff, tiff.getUint32(4, little), EXIF_IFD_POINTER, little);
  if (!pointer || pointer.type !== LONG || pointer.count !== 1) return undefined;
  const exif = tiff.getUint32(pointer.at, little);
  const taken = text(tiff, entry(tiff, exif, DATE_TIME_ORIGINAL, little), little);
  if (taken === undefined) return undefined;
  return { taken, offset: text(tiff, entry(tiff, exif, OFFSET_TIME_ORIGINAL, little), little) };
}

/** One entry of the IFD at `ifd`: its type, its count and where its value is (inline in the entry when it fits in four bytes). */
function entry(tiff: DataView, ifd: number, tag: number, little: boolean): { type: number; count: number; at: number } | undefined {
  if (ifd + 2 > tiff.byteLength) return undefined;
  const entries = tiff.getUint16(ifd, little);
  for (let i = 0; i < entries; i++) {
    const at = ifd + 2 + i * 12;
    if (at + 12 > tiff.byteLength) return undefined;
    if (tiff.getUint16(at, little) === tag) return { type: tiff.getUint16(at + 2, little), count: tiff.getUint32(at + 4, little), at: at + 8 };
  }
  return undefined;
}

/** An ASCII entry's text, without its terminating NUL. */
function text(tiff: DataView, e: { type: number; count: number; at: number } | undefined, little: boolean): string | undefined {
  if (!e || e.type !== ASCII || e.count === 0) return undefined;
  const start = e.count <= 4 ? e.at : tiff.getUint32(e.at, little);
  if (start + e.count > tiff.byteLength) return undefined;
  let s = "";
  for (let i = 0; i < e.count; i++) {
    const c = tiff.getUint8(start + i);
    if (c === 0) break;
    s += String.fromCharCode(c);
  }
  return s;
}

/**
 * `YYYY:MM:DD HH:MM:SS` as a moment: at the offset (`+HH:MM`) when there is
 * one, in this browser's time zone otherwise, as a camera writes its own
 * wall clock. Whole seconds, as the phones read it.
 */
function moment(taken: string, offset: string | undefined): number | undefined {
  const m = /^(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2}):(\d{2})$/.exec(taken.trim());
  if (!m) return undefined;
  const [year, month, day, hour, minute, second] = m.slice(1).map(Number);
  // The month's last day: the day before the next month's first (a camera that never had its clock set writes zeros).
  const last = new Date(0);
  last.setUTCFullYear(year, month, 0);
  if (year < 1 || month < 1 || month > 12 || day < 1 || day > last.getUTCDate() || hour > 23 || minute > 59 || second > 59) return undefined;
  const zone = offset === undefined ? undefined : offsetMinutes(offset.trim());
  if (zone === undefined) {
    const local = new Date(2000, 0, 1, hour, minute, second);
    local.setFullYear(year, month - 1, day);
    return local.getTime();
  }
  const utc = new Date(Date.UTC(2000, 0, 1, hour, minute, second));
  utc.setUTCFullYear(year, month - 1, day);
  return utc.getTime() - zone * 60_000;
}

/** An offset as EXIF writes it (`+02:00`, `-05:30`), in minutes east of UTC; nothing for one that is blank or malformed, as a camera that does not know writes it. */
function offsetMinutes(offset: string): number | undefined {
  if (offset === "Z") return 0;
  const m = /^([+-])(\d{2})(?::?(\d{2}))?$/.exec(offset);
  if (!m) return undefined;
  const hours = Number(m[2]);
  const minutes = Number(m[3] ?? 0);
  if (hours > 18 || minutes > 59) return undefined;
  return (m[1] === "-" ? -1 : 1) * (hours * 60 + minutes);
}
