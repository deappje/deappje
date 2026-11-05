// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { canvasRaster, prepare } from "./image";

// The browser's raster over a canvas that records what it was asked: the
// canvas takes the size the resize chose, the whole bitmap is drawn onto
// it, and the bytes are the JPEG the canvas made at the quality asked for.
// jsdom has no canvas of its own, so the element's drawing is stood in.

afterEach(() => vi.unstubAllGlobals());

describe("the canvas raster", () => {
  it("draws the decoded bitmap at the size asked for and answers the canvas's JPEG", async () => {
    const bitmap = { width: 4000, height: 3000, close: vi.fn() };
    const decode = vi.fn(async () => bitmap);
    vi.stubGlobal("createImageBitmap", decode);
    const calls: unknown[][] = [];
    const context = {
      fillStyle: "",
      imageSmoothingQuality: "low",
      fillRect: (...args: unknown[]) => calls.push(["fillRect", context.fillStyle, ...args]),
      drawImage: (...args: unknown[]) => calls.push(["drawImage", ...args]),
    };
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockImplementation(() => context as unknown as CanvasRenderingContext2D);
    vi.spyOn(HTMLCanvasElement.prototype, "toBlob").mockImplementation(function (this: HTMLCanvasElement, done, type, quality) {
      calls.push(["toBlob", this.width, this.height, type, quality]);
      done(new Blob([new Uint8Array([0xff, 0xd8, this.width >> 8, this.height >> 8])]));
    });

    const file = new File([new Uint8Array(8)], "photo.heic");
    const prepared = await prepare(file, "standard", canvasRaster);
    expect(decode).toHaveBeenCalledWith(file, { imageOrientation: "from-image" });
    expect([prepared.width, prepared.height]).toEqual([1600, 1200]);
    expect([...prepared.full]).toEqual([0xff, 0xd8, 1600 >> 8, 1200 >> 8]);
    expect([...prepared.thumbnail]).toEqual([0xff, 0xd8, 320 >> 8, 240 >> 8]);
    expect(calls).toEqual([
      ["fillRect", "#fff", 0, 0, 1600, 1200],
      ["drawImage", bitmap, 0, 0, 1600, 1200],
      ["toBlob", 1600, 1200, "image/jpeg", 0.82],
      ["fillRect", "#fff", 0, 0, 320, 240],
      ["drawImage", bitmap, 0, 0, 320, 240],
      ["toBlob", 320, 240, "image/jpeg", 0.8],
    ]);
    expect(context.imageSmoothingQuality).toBe("high");
    expect(bitmap.close).toHaveBeenCalledTimes(1);
    vi.restoreAllMocks();
  });

  it("says so when the browser cannot read the file or cannot encode", async () => {
    vi.stubGlobal("createImageBitmap", () => Promise.reject(new DOMException("The source image could not be decoded.")));
    await expect(prepare(new File([], "empty"), "standard", canvasRaster)).rejects.toThrow("This file is not an image the browser can read.");

    const bitmap = { width: 10, height: 10, close: vi.fn() };
    vi.stubGlobal("createImageBitmap", async () => bitmap);
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockImplementation(() => ({ fillRect() {}, drawImage() {} }) as unknown as CanvasRenderingContext2D);
    vi.spyOn(HTMLCanvasElement.prototype, "toBlob").mockImplementation((done) => done(null));
    await expect(prepare(new File([], "x"), "standard", canvasRaster)).rejects.toThrow("This browser could not encode the image.");
    expect(bitmap.close).toHaveBeenCalledTimes(1);
    vi.restoreAllMocks();
  });
});
