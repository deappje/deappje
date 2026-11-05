import { decodeQR } from "qr/decode.js";
import type { Picture, Raster } from "./image";

// The tests' raster: a fixed image whose pixels are a function of their
// position, and an encoder whose output says what it was asked for and
// carries samples of the scaled image, so a test can tell the size, the
// quality and that the whole image was drawn. The canvas is the
// browser's; this stands where it stands.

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
      if (view.byteLength !== 12 || view.getUint32(0) !== FILE_MAGIC) throw new Error("This file is not an image the browser can read.");
      const source = { width: view.getUint32(4), height: view.getUint32(8) };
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
