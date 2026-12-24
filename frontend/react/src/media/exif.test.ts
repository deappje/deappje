import { describe, expect, it } from "vitest";
import { takenAt } from "./exif";
import { prepare } from "./image";
import { jpegWithExif, PLAIN_JPEG, testRaster } from "./testing";

// When a picture was taken, as the browser reads it from the file as
// picked: EXIF's DateTimeOriginal, at OffsetTimeOriginal when the file has
// it and in the browser's time zone when it has not, as the Android shell
// reads it (docs/01-deappje/07-shells.md, "What every shell writes the same").

describe("takenAt", () => {
  it("reads DateTimeOriginal at the offset the camera wrote, in either byte order", () => {
    for (const order of ["MM", "II"] as const) {
      expect(takenAt(jpegWithExif({ taken: "2026:07:14 18:05:09", offset: "+02:00" }, order))).toBe(Date.UTC(2026, 6, 14, 16, 5, 9));
      expect(takenAt(jpegWithExif({ taken: "2026:01:03 07:30:00", offset: "-05:30" }, order))).toBe(Date.UTC(2026, 0, 3, 13, 0, 0));
      expect(takenAt(jpegWithExif({ taken: "2025:12:31 23:59:59", offset: "+00:00" }, order))).toBe(Date.UTC(2025, 11, 31, 23, 59, 59));
    }
  });

  it("reads a date without an offset, or with a blank one, as this browser's wall clock", () => {
    expect(takenAt(jpegWithExif({ taken: "2026:07:14 18:05:09" }))).toBe(new Date(2026, 6, 14, 18, 5, 9).getTime());
    expect(takenAt(jpegWithExif({ taken: "2026:07:14 18:05:09", offset: "   :  " }, "II"))).toBe(new Date(2026, 6, 14, 18, 5, 9).getTime());
  });

  it("has nothing for a file that does not say: no EXIF, an EXIF without the date, a date that is no moment, no JPEG", () => {
    expect(takenAt(PLAIN_JPEG)).toBeUndefined();
    expect(takenAt(jpegWithExif({}))).toBeUndefined();
    expect(takenAt(jpegWithExif({ offset: "+02:00" }))).toBeUndefined();
    // A camera whose clock was never set writes zeros; a day past the month's end is no day.
    expect(takenAt(jpegWithExif({ taken: "0000:00:00 00:00:00" }))).toBeUndefined();
    expect(takenAt(jpegWithExif({ taken: "2026:02:29 12:00:00", offset: "+01:00" }))).toBeUndefined();
    expect(takenAt(jpegWithExif({ taken: "2028:02:29 12:00:00", offset: "+01:00" }))).toBe(Date.UTC(2028, 1, 29, 11, 0, 0));
    expect(takenAt(jpegWithExif({ taken: "yesterday" }))).toBeUndefined();
    expect(takenAt(new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))).toBeUndefined();
    expect(takenAt(new Uint8Array())).toBeUndefined();
  });

  it("stops at a file cut short, and reads nothing past its own bounds", () => {
    const whole = jpegWithExif({ taken: "2026:07:14 18:05:09", offset: "+02:00" });
    // The Exif segment ends where the plain file goes on after its JFIF header.
    const segmentEnd = whole.length - (PLAIN_JPEG.length - 20);
    for (let length = 0; length < segmentEnd; length++) expect(takenAt(whole.subarray(0, length))).toBeUndefined();
    expect(takenAt(whole.subarray(0, segmentEnd))).toBe(Date.UTC(2026, 6, 14, 16, 5, 9));
    // The segment's length says more than the file holds.
    const lying = Uint8Array.from(whole);
    lying[22] = 0xff;
    expect(takenAt(lying)).toBeUndefined();
  });
});

describe("prepare", () => {
  it("reads when it was taken from the file as picked, at every quality, and leaves it out when the file does not say", async () => {
    const file = new File([jpegWithExif({ taken: "2026:07:14 18:05:09", offset: "+02:00" })], "harbour.jpg", { type: "image/jpeg" });
    for (const quality of ["standard", "high", "original"] as const) {
      const prepared = await prepare(file, quality, testRaster());
      expect([prepared.width, prepared.height]).toEqual([8, 6]);
      expect(prepared.takenAtMs).toBe(Date.UTC(2026, 6, 14, 16, 5, 9));
    }
    const plain = await prepare(new File([PLAIN_JPEG], "plain.jpg", { type: "image/jpeg" }), "standard", testRaster());
    expect("takenAtMs" in plain).toBe(false);
  });
});
