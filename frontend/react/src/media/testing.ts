import { decodeQR } from "qr/decode.js";
import type { Picture, Raster } from "./image";

// The tests' raster: a fixed image whose pixels are a function of their
// position, and an encoder whose output says what it was asked for and
// carries samples of the scaled image, so a test can tell the size, the
// quality and that the whole image was drawn. The canvas is the
// browser's; this stands where it stands. A real JPEG is decoded as the
// fixed image at the size its frame header gives, so a file that carries
// what a camera writes goes through the same raster.

const FILE_MAGIC = 0x46495844; // "FIXD"
const ENCODED_MAGIC = 0x454e;
const HEADER = 11;

/** The fixed image's pixel at a position. */
export function pixel(x: number, y: number): number {
  return (x * 7 + y * 13) % 251;
}

/** A picked file holding the fixed image at a size. */
export function fixedImage(width: number, height: number, name = "fixed.jpg"): File {
  const bytes = new Uint8Array(12);
  const view = new DataView(bytes.buffer);
  view.setUint32(0, FILE_MAGIC);
  view.setUint32(4, width);
  view.setUint32(8, height);
  return new File([bytes], name, { type: "image/jpeg" });
}

/** What the test encoder wrote: the size and quality it was asked for, and its samples. */
export function readEncoded(bytes: Uint8Array): { width: number; height: number; quality: number; samples: Uint8Array } {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (view.getUint16(0) !== ENCODED_MAGIC) throw new Error("not the test encoder's output");
  return { width: view.getUint32(2), height: view.getUint32(6), quality: view.getUint8(10) / 100, samples: bytes.subarray(HEADER) };
}

/** The sample the encoder takes at index `i` of `n` from the fixed image of `source` drawn at `width` by `height`. */
export function sampleAt(i: number, n: number, width: number, height: number, source: { width: number; height: number }): number {
  const position = Math.floor((i * width * height) / n);
  const x = position % width;
  const y = Math.floor(position / width);
  return pixel(Math.floor((x * source.width) / width), Math.floor((y * source.height) / height));
}

export interface TestRaster extends Raster {
  /** How many pictures were decoded, and how many let go of. */
  decoded: number;
  closed: number;
  /** Every size and quality the encoder was asked for, in order. */
  encodes: { width: number; height: number; quality: number }[];
}

/**
 * A raster over the fixed image. `density` is the encoder's bytes per
 * pixel at quality 1; a `stubborn` encoder's size ignores the quality, as
 * an image that does not compress would.
 */
export function testRaster(density = 1 / 64, stubborn = false): TestRaster {
  const raster: TestRaster = {
    decoded: 0,
    closed: 0,
    encodes: [],
    async decode(file: Blob): Promise<Picture> {
      const view = new DataView(await file.arrayBuffer());
      const source = view.byteLength === 12 && view.getUint32(0) === FILE_MAGIC ? { width: view.getUint32(4), height: view.getUint32(8) } : jpegSize(view);
      if (!source) throw new Error("This file is not an image the browser can read.");
      raster.decoded += 1;
      return {
        ...source,
        async encode(width, height, quality) {
          raster.encodes.push({ width, height, quality });
          const n = Math.ceil(width * height * density * (stubborn ? 1 : quality));
          const bytes = new Uint8Array(HEADER + n);
          const out = new DataView(bytes.buffer);
          out.setUint16(0, ENCODED_MAGIC);
          out.setUint32(2, width);
          out.setUint32(6, height);
          out.setUint8(10, Math.round(quality * 100));
          for (let i = 0; i < n; i++) bytes[HEADER + i] = sampleAt(i, n, width, height, source);
          return bytes;
        },
        close: () => {
          raster.closed += 1;
        },
      };
    },
  };
  return raster;
}

/** A JPEG's size, from its frame header; nothing for what is no JPEG. */
function jpegSize(view: DataView): { width: number; height: number } | undefined {
  if (view.byteLength < 4 || view.getUint16(0) !== 0xffd8) return undefined;
  for (let at = 2; at + 9 <= view.byteLength; ) {
    const marker = view.getUint16(at);
    // A start of frame (C0 to CF, but for the tables C4, C8 and CC): its height, then its width.
    if (marker >= 0xffc0 && marker <= 0xffcf && ![0xffc4, 0xffc8, 0xffcc].includes(marker)) return { width: view.getUint16(at + 7), height: view.getUint16(at + 5) };
    if (marker === 0xffda) return undefined;
    at += 2 + view.getUint16(at + 2);
  }
  return undefined;
}

/** A real JPEG, 8 by 6 pixels, that says nothing beside its JFIF header: a picture whose file has no EXIF. */
export const PLAIN_JPEG = Uint8Array.from(atob("/9j/4AAQSkZJRgABAQAASABIAAD/wAARCAAGAAgDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwAGBgYGBgYKBgYKDgoKCg4SDg4ODhIXEhISEhIXHBcXFxcXFxwcHBwcHBwcIiIiIiIiJycnJycsLCwsLCwsLCws/9sAQwEHBwcLCgsTCgoTLh8aHy4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4uLi4u/90ABAAB/9oADAMBAAIRAxEAPwDyvStAg46V0P8AYEHtRpXaugoA/9k="), (c) => c.charCodeAt(0));

/** What a camera writes into a JPEG's EXIF, as text: `YYYY:MM:DD HH:MM:SS`, and the offset it was at (`+02:00`). */
export interface ExifDates {
  taken?: string;
  offset?: string;
}

/**
 * The plain JPEG with an APP1 Exif segment after its JFIF header, in either
 * byte order: IFD0 with an orientation and the pointer to the Exif IFD,
 * which holds its version and the dates that are given.
 */
export function jpegWithExif(dates: ExifDates, order: "II" | "MM" = "MM"): Uint8Array<ArrayBuffer> {
  const little = order === "II";
  const ascii = (s: string) => [...s].map((c) => c.charCodeAt(0)).concat(0);
  // Entries in tag order: [tag, type, count, inline bytes or the bytes stored after the IFD].
  const exifEntries: [number, number, number[]][] = [[0x9000, 7, [0x30, 0x32, 0x33, 0x32]]];
  if (dates.taken !== undefined) exifEntries.push([0x9003, 2, ascii(dates.taken)]);
  if (dates.offset !== undefined) exifEntries.push([0x9011, 2, ascii(dates.offset)]);
  const ifd0 = 8;
  const ifd0Size = 2 + 2 * 12 + 4;
  const exif = ifd0 + ifd0Size;
  const exifSize = 2 + exifEntries.length * 12 + 4;
  const stored = exifEntries.reduce((n, [, , bytes]) => n + (bytes.length > 4 ? bytes.length : 0), 0);
  const tiff = new DataView(new ArrayBuffer(exif + exifSize + stored));
  tiff.setUint16(0, little ? 0x4949 : 0x4d4d);
  tiff.setUint16(2, 42, little);
  tiff.setUint32(4, ifd0, little);
  tiff.setUint16(ifd0, 2, little);
  // Orientation, a SHORT: upright.
  tiff.setUint16(ifd0 + 2, 0x0112, little);
  tiff.setUint16(ifd0 + 4, 3, little);
  tiff.setUint32(ifd0 + 6, 1, little);
  tiff.setUint16(ifd0 + 10, 1, little);
  // The Exif IFD's offset, a LONG.
  tiff.setUint16(ifd0 + 14, 0x8769, little);
  tiff.setUint16(ifd0 + 16, 4, little);
  tiff.setUint32(ifd0 + 18, 1, little);
  tiff.setUint32(ifd0 + 22, exif, little);
  tiff.setUint32(ifd0 + 26, 0, little);
  tiff.setUint16(exif, exifEntries.length, little);
  let data = exif + exifSize;
  exifEntries.forEach(([tag, type, bytes], i) => {
    const at = exif + 2 + i * 12;
    tiff.setUint16(at, tag, little);
    tiff.setUint16(at + 2, type, little);
    tiff.setUint32(at + 4, bytes.length, little);
    const target = bytes.length > 4 ? data : at + 8;
    if (bytes.length > 4) {
      tiff.setUint32(at + 8, data, little);
      data += bytes.length;
    }
    bytes.forEach((b, j) => tiff.setUint8(target + j, b));
  });
  tiff.setUint32(exif + 2 + exifEntries.length * 12, 0, little);
  const body = [0x45, 0x78, 0x69, 0x66, 0, 0, ...new Uint8Array(tiff.buffer)];
  const segment = [0xff, 0xe1, (body.length + 2) >> 8, (body.length + 2) & 0xff, ...body];
  // After the start of image and the 18 bytes of the JFIF segment.
  return Uint8Array.from([...PLAIN_JPEG.subarray(0, 20), ...segment, ...PLAIN_JPEG.subarray(20)]);
}

/**
 * What a scanner reads off a QR code the page drew (media/Qr.tsx): the
 * SVG's rectangles painted on a bitmap, four pixels a module, and decoded.
 */
export function scanQr(svg: Element): string {
  const size = Number(svg.getAttribute("viewBox")!.split(" ")[2]);
  const scale = 4;
  const edge = size * scale;
  const data = new Uint8Array(edge * edge * 4).fill(255);
  for (const [, x, y, run] of svg.querySelector("path")!.getAttribute("d")!.matchAll(/M(\d+) (\d+)h(\d+)v1h-\d+z/g)) {
    for (let py = Number(y) * scale; py < (Number(y) + 1) * scale; py++) {
      for (let px = Number(x) * scale; px < (Number(x) + Number(run)) * scale; px++) data.fill(0, (py * edge + px) * 4, (py * edge + px) * 4 + 3);
    }
  }
  return decodeQR({ width: edge, height: edge, data });
}
