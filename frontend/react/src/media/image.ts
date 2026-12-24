// A picked image, made ready for the core: resized to the upload quality
// and, beside it, the thumbnail that travels inside the photo's value
// (docs/01-deappje/01-architecture.md, "The shells", Media;
// 06-object-types.md, type 11). The core encrypts and uploads the bytes it
// is given; what those bytes are is decided here, before it sees them, so
// the upload quality sets what every member gets.

import { takenAt } from "./exif";

/**
 * How a photo is uploaded, the same on every shell
 * (docs/01-deappje/07-shells.md, "What every shell writes the same"):
 * resized to a longest edge and re-encoded as JPEG, or the file as picked.
 */
export type Quality = "standard" | "high" | "original";

export const QUALITIES: Record<Quality, { label: string; resize?: { edge: number; jpeg: number } }> = {
  standard: { label: "Standard (1600 px)", resize: { edge: 1600, jpeg: 0.82 } },
  high: { label: "High (2560 px)", resize: { edge: 2560, jpeg: 0.88 } },
  original: { label: "Original (the file as picked)" },
};

export const DEFAULT_QUALITY: Quality = "standard";

/** What the setting says of its choices, wherever it is offered. */
export const QUALITY_NOTE = "Standard and high resize a photo and encode it again before it is encrypted, which drops what the camera wrote into the file, such as where it was taken; when it was taken is kept with the photo. Original uploads the file whole, with all of that in it.";

export function isQuality(value: unknown): value is Quality {
  return typeof value === "string" && Object.hasOwn(QUALITIES, value);
}

/** The thumbnail's fixed size: its longest edge. */
export const THUMBNAIL_EDGE = 320;
/** The most a thumbnail may be: the core refuses a value with a larger one. */
export const THUMBNAIL_MAX_BYTES = 64 * 1024;
/** The JPEG qualities a thumbnail is tried at, best first. */
const THUMBNAIL_QUALITIES = [0.8, 0.65, 0.5, 0.35];

/** A decoded image the platform can draw at any size. */
export interface Picture {
  width: number;
  height: number;
  /** The whole image drawn at `width` by `height`, as a JPEG at `quality` (0 to 1). */
  encode(width: number, height: number, quality: number): Promise<Uint8Array>;
  /** Lets go of the decoded pixels. */
  close(): void;
}

/** The platform's part: decoding a picked file. A canvas in the browser, a model in a test. */
export interface Raster {
  decode(file: Blob): Promise<Picture>;
}

/** What the core is given for one photo. */
export interface Prepared {
  /** The file for the `full` slot: the image at the upload quality, or the file as picked. */
  full: Uint8Array;
  /** The size of `full`, in pixels. */
  width: number;
  height: number;
  /** The grid image, at most 64 KiB. */
  thumbnail: Uint8Array;
  /** When it was taken, as the camera wrote it into the file as picked (`media/exif.ts`); absent when the file does not say. */
  takenAtMs?: number;
}

/** The size that fits `edge` by `edge` with the same proportions; an image already inside it keeps its size. */
export function fit(width: number, height: number, edge: number): { width: number; height: number } {
  const longest = Math.max(width, height);
  if (longest <= edge) return { width, height };
  const scale = edge / longest;
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

/**
 * The thumbnail: the image at the fixed size, at the best quality that
 * keeps it within 64 KiB. Only an image that no quality brings under the
 * budget at that size is made smaller, since the budget is a rule of the
 * value and the size a convention of the grid.
 */
export async function thumbnail(picture: Picture): Promise<Uint8Array> {
  let { width, height } = fit(picture.width, picture.height, THUMBNAIL_EDGE);
  for (;;) {
    for (const quality of THUMBNAIL_QUALITIES) {
      const bytes = await picture.encode(width, height, quality);
      if (bytes.length <= THUMBNAIL_MAX_BYTES) return bytes;
    }
    if (width === 1 && height === 1) throw new Error("This image has no thumbnail under 64 KiB.");
    ({ width, height } = fit(width, height, Math.max(1, Math.floor(Math.max(width, height) * 0.75))));
  }
}

/**
 * A picked image as the core gets it, and its thumbnail. At standard and
 * high it is resized to the quality's longest edge (never enlarged) and
 * encoded again, which also drops what the camera wrote beside the
 * pixels. At original the file goes as it was picked, whole; it is still
 * decoded, for its size and its thumbnail. When it was taken is read from
 * the file as picked at every quality, as on Android: the value keeps it
 * where a re-encoded file would not.
 */
export async function prepare(file: Blob, quality: Quality, raster: Raster): Promise<Prepared> {
  const picture = await raster.decode(file);
  try {
    const picked = new Uint8Array(await file.arrayBuffer());
    const taken = takenAt(picked);
    const when = taken === undefined ? {} : { takenAtMs: taken };
    const { resize } = QUALITIES[quality];
    if (!resize) return { full: picked, width: picture.width, height: picture.height, thumbnail: await thumbnail(picture), ...when };
    const { width, height } = fit(picture.width, picture.height, resize.edge);
    return { full: await picture.encode(width, height, resize.jpeg), width, height, thumbnail: await thumbnail(picture), ...when };
  } finally {
    picture.close();
  }
}

/**
 * The browser's raster: the file decoded by `createImageBitmap`, upright
 * as its orientation says, and drawn on a canvas at the size asked for.
 * JPEG has no transparency, so the canvas is white under the image.
 */
export const canvasRaster: Raster = {
  async decode(file) {
    let bitmap: ImageBitmap;
    try {
      bitmap = await createImageBitmap(file, { imageOrientation: "from-image" });
    } catch {
      throw new Error("This file is not an image the browser can read.");
    }
    return {
      width: bitmap.width,
      height: bitmap.height,
      async encode(width, height, quality) {
        const canvas = document.createElement("canvas");
        canvas.width = width;
        canvas.height = height;
        const context = canvas.getContext("2d");
        if (!context) throw new Error("This browser cannot draw on a canvas.");
        context.fillStyle = "#fff";
        context.fillRect(0, 0, width, height);
        context.imageSmoothingQuality = "high";
        context.drawImage(bitmap, 0, 0, width, height);
        const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, "image/jpeg", quality));
        if (!blob) throw new Error("This browser could not encode the image.");
        return new Uint8Array(await blob.arrayBuffer());
      },
      close: () => bitmap.close(),
    };
  },
};
