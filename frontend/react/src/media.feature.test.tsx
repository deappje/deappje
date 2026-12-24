// @vitest-environment jsdom
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { OFFLINE } from "./App";
import { body, type Fields } from "./core/objects";
import { addMember, fields, HOUR_MS, newGroup, ofType, syncAll, World } from "./core/testing";
import { createWithPhotos } from "./media/attach";
import { QUALITIES, THUMBNAIL_MAX_BYTES } from "./media/image";
import { setDeviceQuality, setGroupQuality } from "./media/quality";
import { fixedImage, jpegWithExif, PLAIN_JPEG, readEncoded, sampleAt, testRaster } from "./media/testing";
import { supplyWanted } from "./report";
import { when } from "./screens/group/parts";
import { focus, go, indicator, leave, open, PNG } from "./screens/testing";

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
  it("F88 media: picking an image makes a photo whose thumbnail is at most 64 KiB and whose full slot holds the image resized to the upload quality; its reference is named, and it is attached without a network (F36, F55)", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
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
    // Its reference says what the file is called and what it is: a JPEG, whatever was picked.
    expect(f.full).toMatchObject({ slot: "full", name: "fixed.jpg", media_type: "image/jpeg" });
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
    expect(whole.full).toMatchObject({ name: "fixed.jpg", media_type: "image/jpeg" });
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

    // Without a network (F55) the post and its photo are written all the same: the file is attached on the device,
    // the photo waits to be sent, and its full size is answered from the device.
    // Resized again (the group's own choice taken back), a picked PNG goes as a JPEG and is named one.
    setGroupQuality(g, undefined);
    world.server.setOffline(true);
    fireEvent.change(screen.getByLabelText("Photos"), { target: { files: [fixedImage(100, 100, "on the train.png")] } });
    await waitFor(() => expect(screen.getByRole("button", { name: "Post" })).toHaveProperty("disabled", false));
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    const offline = within((await screen.findByText("not a picture", { selector: "p.text" })).closest("li") as HTMLElement);
    await waitFor(() => expect(indicator().textContent).toBe("offline"));
    expect(offline.getByText(/ · sending/)).toBeDefined();
    const waiting = (await ofType(a, g, "Photo")).find((p) => p.pending)!;
    expect(fields<Fields["Photo"]>(waiting).full).toMatchObject({ slot: "full", name: "on the train.jpg", media_type: "image/jpeg" });
    expect(world.server.hasBlob(`g/${g}/o/${waiting.id}/full`)).toBe(false);
    const shown: Blob[] = [];
    URL.createObjectURL = (blob: Blob) => `blob:test/${shown.push(blob)}`;
    URL.revokeObjectURL = () => {};
    fireEvent.click(offline.getByRole("button", { name: "Show Photo full size" }));
    await waitFor(() => expect(offline.getByRole("img", { name: "Photo" }).getAttribute("src")).toBe("blob:test/1"));
    expect(shown[0].type).toBe("image/jpeg");
    expect(readEncoded(new Uint8Array(await shown[0].arrayBuffer()))).toMatchObject({ width: 100, height: 100 });
    // Back online, the next sync uploads the file first and then sends what names it.
    world.server.setOffline(false);
    focus();
    await waitFor(() => expect(indicator().textContent).toBe(""));
    await waitFor(() => expect(screen.queryByText(/ · sending/)).toBeNull());
    expect(world.server.hasBlob(`g/${g}/o/${waiting.id}/full`)).toBe(true);

    // With only the bucket down the file waits and so does the photo that names it; the rest goes.
    world.server.setOutageOf("bucket", true);
    fireEvent.change(screen.getByRole("textbox", { name: "Write a post" }), { target: { value: "while the bucket is down" } });
    fireEvent.change(screen.getByLabelText("Photos"), { target: { files: [fixedImage(50, 50)] } });
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    const stuck = within((await screen.findByText("while the bucket is down", { selector: "p.text" })).closest("li") as HTMLElement);
    // The bucket could not be reached, which is being offline and no failure; the photo is on the screen all the same, waiting.
    await waitFor(() => expect(indicator().textContent).toBe("offline"));
    expect(indicator().getAttribute("title")).toBe(OFFLINE);
    expect(stuck.getByRole("img", { name: "Photo" })).toBeDefined();
    const held = (await ofType(a, g, "Photo")).find((p) => p.pending)!;
    expect(world.server.hasBlob(`g/${g}/o/${held.id}/full`)).toBe(false);
    world.server.setOutageOf("bucket", false);
    focus();
    await waitFor(async () => expect((await a.core.readObject(g, held.id))?.pending).toBe(false));
    await waitFor(() => expect(indicator().textContent).toBe(""));
    expect(world.server.hasBlob(`g/${g}/o/${held.id}/full`)).toBe(true);
    await syncAll(a, b);
    // The other device reads the name and the type from the reference, and downloads what was attached offline.
    const theirs = fields<Fields["Photo"]>(await b.core.readObject(g, waiting.id));
    expect(theirs.full).toMatchObject({ name: "on the train.jpg", media_type: "image/jpeg" });
    expect(readEncoded(await b.core.downloadFile(g, waiting.id, theirs.full!))).toMatchObject({ width: 100, height: 100 });
    expect((await ofType(b, g, "Post")).map((p) => (p.body.fields as Fields["Post"]).text).sort()).toEqual(["as it is", "not a picture", "the harbour", "two more", "while the bucket is down"]);
    expect(await ofType(b, g, "Photo")).toHaveLength(6);
    a.dispose();
    b.dispose();
  });

  it("F88 when a photo was taken: read from what the camera wrote into the picked JPEG before it is resized, at its offset, and unset for a file that does not say; every member reads it", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Taken");
    await addMember(a, b, g);
    const album = await a.core.createObject(g, undefined, body("Album", { title: "Trip" }));
    await syncAll(a, b);
    open(a, `/g/${g}/photos/${album}`, testRaster());
    await screen.findByText("No photos in this album yet.");

    // Two real JPEGs, at the default quality (re-encoded, which drops what the camera wrote): one says when, the other nothing.
    const camera = new File([jpegWithExif({ taken: "2026:07:14 18:05:09", offset: "+02:00" })], "harbour.jpg", { type: "image/jpeg" });
    const plain = new File([PLAIN_JPEG], "plain.jpg", { type: "image/jpeg" });
    fireEvent.change(screen.getByLabelText("Add photos"), { target: { files: [camera, plain] } });
    await waitFor(() => expect(screen.getAllByRole("img", { name: "Photo" })).toHaveLength(2));
    await waitFor(() => expect(indicator().textContent).toBe(""));
    await waitFor(async () => expect((await ofType(a, g, "Photo")).every((p) => !p.pending)).toBe(true));
    const byName = async (x: typeof a, name: string) => fields<Fields["Photo"]>((await ofType(x, g, "Photo")).find((p) => fields<Fields["Photo"]>(p).full?.name === name));
    const taken = Date.UTC(2026, 6, 14, 16, 5, 9);
    expect(await byName(a, "harbour.jpg")).toMatchObject({ width: 8, height: 6, taken_at: taken });
    expect((await byName(a, "plain.jpg")).taken_at).toBeUndefined();
    // The value carries it to the others: the file they get no longer says.
    await b.core.sync();
    expect((await byName(b, "harbour.jpg")).taken_at).toBe(taken);
    expect((await byName(b, "plain.jpg")).taken_at).toBeUndefined();

    // At full size the photo says when it was taken; the other says nothing of it.
    const photos = await ofType(a, g, "Photo");
    const id = (name: string) => photos.find((p) => fields<Fields["Photo"]>(p).full?.name === name)!.id;
    go(`/g/${g}/photos/${album}/${id("harbour.jpg")}`);
    await screen.findByText(`Taken ${when(taken)}`);
    go(`/g/${g}/photos/${album}/${id("plain.jpg")}`);
    await screen.findByRole("button", { name: "Add a caption" });
    expect(screen.queryByText(/^Taken /)).toBeNull();
    a.dispose();
    b.dispose();
  });

  it("F37 expired file: a full size the bucket let go is asked for, put back by a browser that still holds it, and shown again", async () => {
    const { A, B } = world.users();
    const a = await world.browser(A);
    const b = await world.browser(B);
    const g = await newGroup(a, "Expired");
    await addMember(a, b, g);
    // Anna's browser attaches a photo, so it holds the file's bytes; a second one goes up without the shell keeping it.
    const raster = testRaster();
    const kept = await createWithPhotos(a.core, g, undefined, body("Post", { text: "kept by Anna's browser" }), [fixedImage(400, 300)], "standard", raster);
    const lost = await a.core.createObject(g, undefined, body("Post", { text: "kept by nobody" }));
    const orphan = await a.core.createObject(g, lost, body("Photo", { width: 1, height: 1, caption: "", thumbnail: [...PNG] }));
    await a.core.editObject(g, orphan, body("Photo", { width: 1, height: 1, caption: "", thumbnail: [...PNG], full: await a.core.uploadFile(g, orphan, "full", Uint8Array.of(1, 2, 3)) }));
    await syncAll(a, b);
    const photo = (await ofType(a, g, "Photo")).find((p) => p.parent_id === kept)!;
    const blob = `g/${g}/o/${photo.id}/full`;
    expect(world.server.hasBlob(blob)).toBe(true);

    // Twenty-eight days on the bucket has let both files go.
    world.server.advance(28 * 24 * HOUR_MS);
    world.server.expireFiles();
    expect(world.server.hasBlob(blob)).toBe(false);
    const shown: Blob[] = [];
    URL.createObjectURL = (made: Blob) => `blob:test/${shown.push(made)}`;
    URL.revokeObjectURL = () => {};
    open(b, `/g/${g}`);
    const entry = (text: string) => within((screen.getByText(text, { selector: "p.text" }).closest("li")) as HTMLElement);
    await screen.findByText("kept by Anna's browser", { selector: "p.text" });
    // Opened, the photo says the file is gone and that the group's devices were asked for it.
    fireEvent.click(entry("kept by Anna's browser").getByRole("button", { name: "Show Photo full size" }));
    await entry("kept by Anna's browser").findByText(/^The server no longer has this file\. The group's devices were asked for it/);
    fireEvent.click(entry("kept by nobody").getByRole("button", { name: "Show Photo full size" }));
    await entry("kept by nobody").findByText(/^The server no longer has this file\. The group's devices were asked for it/);

    // Anna's next sync names both; her browser supplies the one it still holds, and only that one.
    const report = await a.core.sync();
    expect(report.files_wanted.map((w) => w.object_id).sort()).toEqual([photo.id, orphan].sort());
    await supplyWanted(a.client, report);
    expect(world.server.hasBlob(blob)).toBe(true);
    expect(world.server.hasBlob(`g/${g}/o/${orphan}/full`)).toBe(false);
    // Bob's next sync says it was put back: the photo fetches it again and shows it.
    focus();
    await waitFor(() => expect(entry("kept by Anna's browser").getByRole("img", { name: "Photo" }).getAttribute("src")).toMatch(/^blob:test\//));
    expect(entry("kept by Anna's browser").queryByText(/no longer has this file/)).toBeNull();
    expect(readEncoded(new Uint8Array(await shown.at(-1)!.arrayBuffer()))).toMatchObject({ width: 400, height: 300 });
    // The other is still asked for.
    expect(entry("kept by nobody").getByText(/were asked for it/)).toBeDefined();

    // With nobody answering until the request has run out, the answer is that it is gone.
    world.windowPasses();
    focus();
    await entry("kept by nobody").findByText("The server no longer has this file, and no device of the group holds it any more.");
    a.dispose();
    b.dispose();
  });
});
