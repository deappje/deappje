import { describe, expect, it } from "vitest";
import { fit, prepare, QUALITIES, thumbnail, THUMBNAIL_EDGE, THUMBNAIL_MAX_BYTES } from "./image";
import { deviceQuality, groupQuality, setDeviceQuality, setGroupQuality, uploadQuality } from "./quality";
import { fixedImage, readEncoded, sampleAt, testRaster } from "./testing";

// Media, F88's unit half (docs/01-deappje/03-testing.md): the resize to
// the upload quality and the thumbnail's budget, over a fixed image and a
// model of the canvas (media/testing.ts).

describe("fit", () => {
  it("brings the longest edge down to the box and keeps the proportions", () => {
    expect(fit(4000, 3000, 2048)).toEqual({ width: 2048, height: 1536 });
    expect(fit(3000, 4000, 2048)).toEqual({ width: 1536, height: 2048 });
    expect(fit(4000, 3000, 320)).toEqual({ width: 320, height: 240 });
    expect(fit(5000, 5000, 1280)).toEqual({ width: 1280, height: 1280 });
  });

  it("never enlarges, and never rounds an edge away", () => {
    expect(fit(800, 600, 2048)).toEqual({ width: 800, height: 600 });
    expect(fit(2048, 100, 2048)).toEqual({ width: 2048, height: 100 });
    expect(fit(10_000, 3, 1280)).toEqual({ width: 1280, height: 1 });
    expect(fit(1, 1, 320)).toEqual({ width: 1, height: 1 });
  });
});

describe("prepare", () => {
  it("resizes the fixed image to each upload quality and encodes it at that quality", async () => {
    for (const [quality, edge, jpeg] of [["standard", 1600, 0.82], ["high", 2560, 0.88]] as const) {
      expect(QUALITIES[quality].resize).toEqual({ edge, jpeg });
      const raster = testRaster();
      const prepared = await prepare(fixedImage(6000, 4000), quality, raster);
      const size = { width: edge, height: Math.round((edge * 4000) / 6000) };
      expect({ width: prepared.width, height: prepared.height }).toEqual(size);
      expect(readEncoded(prepared.full)).toMatchObject({ ...size, quality: jpeg });
      expect(raster.encodes[0]).toEqual({ ...size, quality: jpeg });
      expect([raster.decoded, raster.closed]).toEqual([1, 1]);
    }
  });

  it("uploads the file as picked at original: its own bytes, its own size, and still a thumbnail", async () => {
    expect(QUALITIES.original.resize).toBeUndefined();
    const raster = testRaster();
    const file = fixedImage(6000, 4000);
    const prepared = await prepare(file, "original", raster);
    expect(prepared.full).toEqual(new Uint8Array(await file.arrayBuffer()));
    expect([prepared.width, prepared.height]).toEqual([6000, 4000]);
    // The only thing encoded is the thumbnail, at its fixed size.
    expect(raster.encodes).toEqual([{ width: 320, height: 213, quality: 0.8 }]);
    expect(readEncoded(prepared.thumbnail)).toMatchObject({ width: 320, height: 213 });
    expect(prepared.thumbnail.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
    expect([raster.decoded, raster.closed]).toEqual([1, 1]);
    // What is no image is refused at original too: a photo has a size and a thumbnail.
    await expect(prepare(new File([new Uint8Array(40)], "notes.txt"), "original", raster)).rejects.toThrow("not an image");
  });

  it("draws the whole image, not a part of it", async () => {
    const source = { width: 4000, height: 3000 };
    const prepared = await prepare(fixedImage(source.width, source.height), "standard", testRaster());
    const { width, height, samples } = readEncoded(prepared.full);
    expect([width, height]).toEqual([1600, 1200]);
    for (const i of [0, 1, 17, samples.length >> 1, samples.length - 1]) expect(samples[i]).toBe(sampleAt(i, samples.length, width, height, source));
    // The last sample is from the image's far corner region, the first from its origin.
    expect(samples[0]).toBe(0);
    const thumb = readEncoded(prepared.thumbnail);
    expect(thumb.samples[thumb.samples.length - 1]).toBe(sampleAt(thumb.samples.length - 1, thumb.samples.length, thumb.width, thumb.height, source));
  });

  it("uploads an image already inside the quality at its own size, and a portrait upright", async () => {
    const small = await prepare(fixedImage(800, 600), "high", testRaster());
    expect([small.width, small.height]).toEqual([800, 600]);
    expect(readEncoded(small.full)).toMatchObject({ width: 800, height: 600 });
    const portrait = await prepare(fixedImage(3000, 4000), "high", testRaster());
    expect([portrait.width, portrait.height]).toEqual([1920, 2560]);
    expect(readEncoded(portrait.thumbnail)).toMatchObject({ width: 240, height: 320 });
  });

  it("makes the thumbnail at the fixed size, whatever the upload quality", async () => {
    for (const quality of ["standard", "high", "original"] as const) {
      const prepared = await prepare(fixedImage(4000, 3000), quality, testRaster());
      expect(readEncoded(prepared.thumbnail)).toMatchObject({ width: THUMBNAIL_EDGE, height: 240, quality: 0.8 });
      expect(prepared.thumbnail.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
    }
    // A small image's thumbnail is the image: nothing is enlarged.
    expect(readEncoded((await prepare(fixedImage(100, 80), "standard", testRaster())).thumbnail)).toMatchObject({ width: 100, height: 80 });
  });

  it("lets go of the picture when the encoder fails, and refuses what is no image", async () => {
    const raster = testRaster();
    await expect(prepare(new File([new Uint8Array(40)], "notes.txt"), "standard", raster)).rejects.toThrow("not an image");
    expect([raster.decoded, raster.closed]).toEqual([0, 0]);
    const failing = testRaster();
    const decode = failing.decode;
    failing.decode = async (file) => ({ ...(await decode(file)), encode: () => Promise.reject(new Error("out of memory")) });
    await expect(prepare(fixedImage(10, 10), "standard", failing)).rejects.toThrow("out of memory");
    expect([failing.decoded, failing.closed]).toEqual([1, 1]);
  });
});

describe("the thumbnail's budget", () => {
  it("is 64 KiB, the most the core takes inside a value", () => {
    expect(THUMBNAIL_MAX_BYTES).toBe(65_536);
  });

  it("gives up quality before size: a dense image keeps the fixed size at a lower quality", async () => {
    // 320 x 240 at one byte a pixel is 76,800 bytes at full quality: over at 0.8 too (61,440 is under).
    const fits = testRaster(1);
    const first = readEncoded(await thumbnail(await fits.decode(fixedImage(4000, 3000))));
    expect(first).toMatchObject({ width: 320, height: 240, quality: 0.8 });
    // At 1.5 bytes a pixel 0.8 gives 92,160 and 0.65 gives 74,880; 0.5 gives 57,600.
    const dense = testRaster(1.5);
    const bytes = await thumbnail(await dense.decode(fixedImage(4000, 3000)));
    expect(readEncoded(bytes)).toMatchObject({ width: 320, height: 240, quality: 0.5 });
    expect(bytes.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
    expect(dense.encodes).toEqual([
      { width: 320, height: 240, quality: 0.8 },
      { width: 320, height: 240, quality: 0.65 },
      { width: 320, height: 240, quality: 0.5 },
    ]);
  });

  it("gives up size only when no quality fits: an image that does not compress is made smaller until it does", async () => {
    // Three bytes a pixel whatever the quality: 320 x 240 is 230,400 bytes, 240 x 180 is 129,600, 180 x 135 is 72,900, 135 x 101 is 40,905.
    const stubborn = testRaster(3, true);
    const bytes = await thumbnail(await stubborn.decode(fixedImage(4000, 3000)));
    expect(bytes.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
    expect(readEncoded(bytes)).toMatchObject({ width: 135, height: 101, quality: 0.8 });
    expect(stubborn.encodes.filter((e) => e.width === 320)).toHaveLength(4);
    expect(new Set(stubborn.encodes.map((e) => e.width))).toEqual(new Set([320, 240, 180, 135]));
  });

  it("holds for every shape of image at every quality", async () => {
    for (const [w, h] of [[4000, 3000], [3000, 4000], [12_000, 500], [320, 240], [64, 64], [1, 1]]) {
      for (const density of [1 / 64, 1, 2.5]) {
        const prepared = await prepare(fixedImage(w, h), "standard", testRaster(density, density > 2));
        expect(prepared.thumbnail.length, `${w}x${h} at ${density}`).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
        const thumb = readEncoded(prepared.thumbnail);
        expect(Math.max(thumb.width, thumb.height)).toBeLessThanOrEqual(THUMBNAIL_EDGE);
      }
    }
  });
});

describe("the upload quality", () => {
  function store(): Pick<Storage, "getItem" | "setItem" | "removeItem"> {
    const kept = new Map<string, string>();
    return { getItem: (k) => kept.get(k) ?? null, setItem: (k, v) => void kept.set(k, v), removeItem: (k) => void kept.delete(k) };
  }

  it("is standard until chosen, per device, and a group's own choice comes first", () => {
    const s = store();
    expect(deviceQuality(s)).toBe("standard");
    expect(uploadQuality("g1", s)).toBe("standard");
    setDeviceQuality("high", s);
    expect(deviceQuality(s)).toBe("high");
    expect(uploadQuality("g1", s)).toBe("high");
    setGroupQuality("g1", "original", s);
    expect(groupQuality("g1", s)).toBe("original");
    expect(uploadQuality("g1", s)).toBe("original");
    expect(uploadQuality("g2", s)).toBe("high");
    setGroupQuality("g1", undefined, s);
    expect(groupQuality("g1", s)).toBeUndefined();
    expect(uploadQuality("g1", s)).toBe("high");
  });

  it("falls back to the default over a store that refuses or holds something else", () => {
    const refusing = { getItem: () => { throw new Error("denied"); }, setItem: () => { throw new Error("denied"); }, removeItem: () => { throw new Error("denied"); } };
    expect(uploadQuality("g1", refusing)).toBe("standard");
    expect(() => setDeviceQuality("high", refusing)).not.toThrow();
    const s = store();
    // A choice of before the three were settled is no choice any more.
    s.setItem("deappje.quality", "medium");
    expect(deviceQuality(s)).toBe("standard");
  });
});
