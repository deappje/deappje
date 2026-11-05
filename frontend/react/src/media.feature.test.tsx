// @vitest-environment jsdom
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { Fields } from "./core/objects";
import { addMember, fields, newGroup, ofType, syncAll, World } from "./core/testing";
import { QUALITIES, THUMBNAIL_MAX_BYTES } from "./media/image";
import { setDeviceQuality, setGroupQuality } from "./media/quality";
import { fixedImage, readEncoded, sampleAt, testRaster } from "./media/testing";
import { indicator, leave, open } from "./screens/testing";

// Feature suite, F88 (docs/01-deappje/03-testing.md): media. The picker
// is the platform's and is not driven: the scenario starts where it ends,
// at the file input's change. The resize itself is media/image.test.ts.

let world: World;
beforeAll(async () => {
  world = await World.open(88);
});
afterAll(() => world?.free());
afterEach(leave);

describe("media", () => {
  it("F88 media: picking an image makes a photo whose thumbnail is at most 64 KiB and whose full slot holds the image resized to the upload quality", async () => {
    const { A, B } = world.users();
    // A's network can lose an upload on its way to the bucket (the model server's outage stops the relay only).
    let uploadsLost = false;
    const a = await world.browser(A, undefined, { send: (request) => (uploadsLost && request.method === "PUT" ? Promise.reject(new Error("the upload was lost")) : world.server.send(request)) });
    const b = await world.browser(B);
    const g = await newGroup(a, "Harbour");
    await addMember(a, b, g);
    const raster = testRaster();
    const source = { width: 4000, height: 3000 };
    open(a, `/g/${g}`, raster);
    await screen.findByText("Nothing posted yet.");

    /** Composes a post with the fixed image picked for it, and answers the photo it made. */
    const postWith = async (text: string, ...files: File[]) => {
      fireEvent.change(screen.getByRole("textbox", { name: "Write a post" }), { target: { value: text } });
      fireEvent.change(screen.getByLabelText("Photos"), { target: { files } });
      fireEvent.click(screen.getByRole("button", { name: "Post" }));
      const entry = (await screen.findByText(text, { selector: "p.text" })).closest("li")!;
      await waitFor(() => expect(indicator().textContent).toBe(""));
      const post = (await ofType(a, g, "Post")).find((p) => (p.body.fields as Fields["Post"]).text === text)!;
      const photos = (await ofType(a, g, "Photo")).filter((p) => p.parent_id === post.id);
      return { entry, post, photos };
    };

    // At the default quality, standard: 1600 on the longest edge.
    const first = await postWith("the harbour", fixedImage(source.width, source.height));
    expect(first.photos).toHaveLength(1);
    const photo = first.photos[0];
    const f = fields<Fields["Photo"]>(photo);
    expect(photo).toMatchObject({ author: A, pending: false });
    expect([f.width, f.height, f.caption]).toEqual([1600, 1200, ""]);

    // The thumbnail: inside the value, at the fixed size, within the core's 64 KiB.
    expect(f.thumbnail.length).toBeGreaterThan(0);
    expect(f.thumbnail.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);
    expect(readEncoded(Uint8Array.from(f.thumbnail))).toMatchObject({ width: 320, height: 240 });
    const image = within(first.entry).getByRole("img", { name: "Photo" });
    expect(image.getAttribute("src")).toBe(`data:application/octet-stream;base64,${btoa(String.fromCharCode(...f.thumbnail))}`);

    // The full slot: the image resized to the upload quality, what the core encrypted and uploaded.
    expect(f.full).toMatchObject({ slot: "full" });
    expect(world.server.hasBlob(`g/${g}/o/${photo.id}/full`)).toBe(true);
    await syncAll(b);
    const seen = fields<Fields["Photo"]>(await b.core.readObject(g, photo.id));
    expect(seen.thumbnail).toEqual(f.thumbnail);
    const full = await b.core.downloadFile(g, photo.id, seen.full!);
    expect(f.full!.size).toBe(full.length + 24 + 16);
    const decoded = readEncoded(full);
    expect(decoded).toMatchObject({ width: 1600, height: 1200, quality: QUALITIES.standard.resize!.jpeg });
    for (const i of [0, 99, decoded.samples.length - 1]) expect(decoded.samples[i]).toBe(sampleAt(i, decoded.samples.length, 1600, 1200, source));
    // One decode for the one file, let go of afterwards; the form is empty again.
    expect([raster.decoded, raster.closed]).toEqual([1, 1]);
    expect(screen.getByRole("textbox", { name: "Write a post" })).toHaveProperty("value", "");
    expect((screen.getByLabelText("Photos") as HTMLInputElement).files).toHaveLength(0);

    // This device's quality, then the group's own on top of it; several images at once.
    setDeviceQuality("high");
    const second = await postWith("two more", fixedImage(source.width, source.height), fixedImage(600, 800));
    expect(second.photos.map((p) => fields<Fields["Photo"]>(p)).map((p) => [p.width, p.height]).sort()).toEqual([[2560, 1920], [600, 800]].sort());
    expect(within(second.entry).getAllByRole("img")).toHaveLength(2);
    // Original: the file as picked, whole and not encoded again; its size and its thumbnail are still the photo's.
    setGroupQuality(g, "original");
    const picked = fixedImage(source.width, source.height);
    const third = await postWith("as it is", picked);
    const whole = fields<Fields["Photo"]>(third.photos[0]);
    expect([whole.width, whole.height]).toEqual([4000, 3000]);
    expect(await a.core.downloadFile(g, third.photos[0].id, whole.full!)).toEqual(new Uint8Array(await picked.arrayBuffer()));
    expect(readEncoded(Uint8Array.from(whole.thumbnail))).toMatchObject({ width: 320, height: 240 });
    for (const p of [...second.photos, ...third.photos]) expect(fields<Fields["Photo"]>(p).thumbnail.length).toBeLessThanOrEqual(THUMBNAIL_MAX_BYTES);

    // A file that is no image, and an upload that does not get through: said, and nothing is left behind.
    const before = (await a.core.listObjects(g)).length;
    fireEvent.change(screen.getByRole("textbox", { name: "Write a post" }), { target: { value: "not a picture" } });
    fireEvent.change(screen.getByLabelText("Photos"), { target: { files: [new File([new Uint8Array(30)], "notes.txt")] } });
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    await screen.findByText("This file is not an image the browser can read.");
    expect(screen.queryByText("not a picture", { selector: "p.text" })).toBeNull();
    expect(screen.getByRole("textbox", { name: "Write a post" })).toHaveProperty("value", "not a picture");
    expect(await a.core.listObjects(g)).toHaveLength(before);

    uploadsLost = true;
    fireEvent.change(screen.getByLabelText("Photos"), { target: { files: [fixedImage(100, 100)] } });
    await waitFor(() => expect(screen.getByRole("button", { name: "Post" })).toHaveProperty("disabled", false));
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    await screen.findByText(/the upload was lost/, { selector: "p.notice-error" });
    expect(screen.queryByText("not a picture", { selector: "p.text" })).toBeNull();
    expect(screen.getByRole("textbox", { name: "Write a post" })).toHaveProperty("value", "not a picture");
    expect(await a.core.listObjects(g)).toHaveLength(before);
    // The same form sent again once the network is back makes the one post.
    uploadsLost = false;
    await waitFor(() => expect(screen.getByRole("button", { name: "Post" })).toHaveProperty("disabled", false));
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    await screen.findByText("not a picture", { selector: "p.text" });
    await waitFor(() => expect(indicator().textContent).toBe(""));
    expect(screen.queryByText(/the upload was lost/)).toBeNull();
    await syncAll(a, b);
    expect((await ofType(b, g, "Post")).map((p) => (p.body.fields as Fields["Post"]).text).sort()).toEqual(["as it is", "not a picture", "the harbour", "two more"]);
    expect(await ofType(b, g, "Photo")).toHaveLength(5);
    a.dispose();
    b.dispose();
  });
});
