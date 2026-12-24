import { type FormEvent, useState } from "react";
import { body, type Typed } from "../../core/objects";
import { addPhoto } from "../../media/attach";
import { useRaster } from "../../media/platform";
import { uploadQuality } from "../../media/quality";
import { inlineImage } from "../../media/show";
import { navigate, useLinkClick } from "../../router";
import type { SectionProps } from "./data";
import { Byline, Comments, Photo, PickPhotos, Reactions, when } from "./parts";

/**
 * A group's photos: the albums with their covers, an album's photos, and
 * one photo at full size with its caption, comments and reactions. The
 * path names the album and the photo, so each is a place to link to.
 */
export function Photos(ctx: SectionProps) {
  const album = ctx.data.one(ctx.rest[0], "Album");
  const photo = ctx.data.one(ctx.rest[1], "Photo");
  if (ctx.rest.length === 0) return <Albums {...ctx} />;
  if (!album) return <Gone ctx={ctx} what="This album is not here (any more)." />;
  if (ctx.rest.length === 1) return <Album ctx={ctx} album={album} />;
  if (!photo || photo.parent_id !== album.id) return <Gone ctx={ctx} what="This photo is not here (any more)." to={album.id} />;
  return <OnePhoto ctx={ctx} album={album} photo={photo} />;
}

function Gone({ ctx, what, to }: { ctx: SectionProps; what: string; to?: string }) {
  const onLink = useLinkClick();
  return (
    <p className="notice">
      {what}{" "}
      <a href={`${ctx.base}/photos${to ? `/${to}` : ""}`} onClick={onLink}>
        {to ? "Back to the album" : "Back to the albums"}
      </a>
    </p>
  );
}

function Albums({ client, groupId, data, write, base, reads }: SectionProps) {
  const onLink = useLinkClick();
  const albums = data.all("Album");
  const [title, setTitle] = useState("");

  const create = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = title.trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.createObject(groupId, undefined, body("Album", { title: trimmed })))) setTitle("");
  };

  return (
    <>
      {albums.length === 0 ? (
        <p className="notice">No albums yet.</p>
      ) : (
        <ul className="tiles">
          {albums.map((album) => {
            // The cover is the photo the album names; an album that names none shows none.
            const cover = inlineImage(data.one(album.body.fields.cover_photo_id, "Photo")?.body.fields.thumbnail ?? []);
            return (
              <li key={album.id} className={album.pending ? "pending" : ""}>
                <a href={`${base}/photos/${album.id}`} onClick={onLink} className="tile">
                  {cover ? <img src={cover} alt="" className="tile-cover" /> : <span className="tile-cover tile-empty" aria-hidden="true" />}
                  <span>{album.body.fields.title}</span>
                </a>
              </li>
            );
          })}
        </ul>
      )}
      {!reads && (
        <form className="row" onSubmit={create}>
          <input value={title} onChange={(e) => setTitle(e.target.value)} placeholder="A new album's title" aria-label="A new album's title" disabled={write.busy} />
          <button type="submit" disabled={write.busy || !title.trim()}>
            Create
          </button>
        </form>
      )}
    </>
  );
}

function Album({ ctx, album }: { ctx: SectionProps; album: Typed<"Album"> }) {
  const { client, groupId, data, write, base, reads } = ctx;
  const onLink = useLinkClick();
  const raster = useRaster();
  const photos = data.children(album.id, "Photo");
  const [title, setTitle] = useState<string | undefined>();
  const [round, setRound] = useState(0);
  const here = `${base}/photos/${album.id}`;

  const add = async (files: File[]) => {
    if (files.length === 0) return;
    await write.run(async () => {
      for (const file of files) await addPhoto(client.core, groupId, album.id, file, uploadQuality(groupId), raster);
    });
    setRound((r) => r + 1);
  };

  const rename = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = (title ?? "").trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.editObject(groupId, album.id, body("Album", { ...album.body.fields, title: trimmed })))) setTitle(undefined);
  };

  const remove = async () => {
    if (await write.run(() => client.core.deleteObject(groupId, album.id))) navigate(`${base}/photos`, true);
  };

  return (
    <>
      <p className="meta">
        <a href={`${base}/photos`} onClick={onLink}>
          Albums
        </a>
      </p>
      {title === undefined ? (
        <h3>{album.body.fields.title}</h3>
      ) : (
        <form className="row" onSubmit={rename}>
          <input value={title} onChange={(e) => setTitle(e.target.value)} aria-label="The album's title" autoFocus />
          <button type="submit" disabled={write.busy || !title.trim()}>
            Save
          </button>
          <button type="button" onClick={() => setTitle(undefined)}>
            Cancel
          </button>
        </form>
      )}
      {photos.length === 0 ? (
        <p className="notice">No photos in this album yet.</p>
      ) : (
        <ul className="tiles">
          {photos.map((p) => {
            const small = inlineImage(p.body.fields.thumbnail);
            const alt = p.body.fields.caption || "Photo";
            return (
              <li key={p.id} className={p.pending ? "pending" : ""}>
                <a href={`${here}/${p.id}`} onClick={onLink} className="tile">
                  {small ? <img src={small} alt={alt} className="tile-cover" /> : <span className="tile-cover tile-empty">{alt}</span>}
                </a>
                {album.body.fields.cover_photo_id === p.id && <span className="meta">Cover</span>}
              </li>
            );
          })}
        </ul>
      )}
      {!reads && (
        <>
          <p className="actions">
            <PickPhotos label="Add photos" onPick={(files) => void add(files)} disabled={write.busy} round={round} />
          </p>
          <p className="actions">
            <button type="button" className="link" onClick={() => setTitle(album.body.fields.title)} disabled={write.busy}>
              Rename the album
            </button>
            <button type="button" className="link" onClick={() => void remove()} disabled={write.busy}>
              Delete the album
            </button>
          </p>
        </>
      )}
    </>
  );
}

function OnePhoto({ ctx, album, photo }: { ctx: SectionProps; album: Typed<"Album">; photo: Typed<"Photo"> }) {
  const { client, groupId, data, write, base, reads } = ctx;
  const onLink = useLinkClick();
  const [caption, setCaption] = useState<string | undefined>();
  const isCover = album.body.fields.cover_photo_id === photo.id;
  const back = `${base}/photos/${album.id}`;

  const saveCaption = async (e: FormEvent) => {
    e.preventDefault();
    if (caption === undefined) return;
    if (await write.run(() => client.core.editObject(groupId, photo.id, body("Photo", { ...photo.body.fields, caption: caption.trim() })))) setCaption(undefined);
  };

  const remove = async () => {
    if (await write.run(() => client.core.deleteObject(groupId, photo.id))) navigate(back, true);
  };

  return (
    <>
      <p className="meta">
        <a href={`${base}/photos`} onClick={onLink}>
          Albums
        </a>
        {" · "}
        <a href={back} onClick={onLink}>
          {album.body.fields.title}
        </a>
      </p>
      <Photo photo={photo} ctx={ctx} large />
      {photo.body.fields.taken_at !== undefined && <p className="meta">Taken {when(photo.body.fields.taken_at)}</p>}
      {caption === undefined ? (
        <p className="text">{photo.body.fields.caption}</p>
      ) : (
        <form className="row" onSubmit={saveCaption}>
          <input value={caption} onChange={(e) => setCaption(e.target.value)} aria-label="The photo's caption" autoFocus />
          <button type="submit" disabled={write.busy}>
            Save
          </button>
          <button type="button" onClick={() => setCaption(undefined)}>
            Cancel
          </button>
        </form>
      )}
      <Byline of={photo} data={data} />
      {!reads && (
        <p className="actions">
          <button type="button" className="link" onClick={() => setCaption(photo.body.fields.caption)} disabled={write.busy}>
            {photo.body.fields.caption ? "Change the caption" : "Add a caption"}
          </button>
          {isCover ? (
            <span className="meta">This is the album's cover.</span>
          ) : (
            <button type="button" className="link" onClick={() => void write.run(() => client.core.editObject(groupId, album.id, body("Album", { ...album.body.fields, cover_photo_id: photo.id })))} disabled={write.busy}>
              Use as the cover
            </button>
          )}
          <button type="button" className="link" onClick={() => void remove()} disabled={write.busy}>
            Delete the photo
          </button>
        </p>
      )}
      <Reactions of={photo.id} ctx={ctx} />
      <Comments of={photo.id} ctx={ctx} />
    </>
  );
}
