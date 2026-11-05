import { type FormEvent, type ReactNode, useEffect, useState } from "react";
import { describeError, isClientClosed, type ReactionCount } from "../../core";
import { body, type Typed } from "../../core/objects";
import { imageType, inlineImage } from "../../media/show";
import type { SectionProps } from "./data";

// What several sections draw the same way: who wrote something and when,
// a text its author may change, the photos, comments and reactions under
// an object.

export function when(ms: number): string {
  return new Date(ms).toLocaleString();
}

type Context = Pick<SectionProps, "client" | "groupId" | "userId" | "data" | "write" | "reads">;

/** Who wrote it and when, whether it was edited, whether it still waits to be sent. */
export function Byline({ of, data, children }: { of: { author: string; authored_at_ms: number; edited_at_ms: number; pending: boolean }; data: SectionProps["data"]; children?: ReactNode }) {
  return (
    <p className="meta">
      {data.nameOf(of.author)} · {when(of.authored_at_ms)}
      {of.edited_at_ms !== of.authored_at_ms && " (edited)"}
      {of.pending && " · sending"}
      {children}
    </p>
  );
}

/**
 * A text with its byline. Its author may change it and delete it; nobody
 * else is offered either (the core refuses another member's edit of a
 * post, a comment or a message anyway). Where deleting it takes more than
 * the text along, `takes` says what, and the delete asks first.
 */
export function Text({ of, text, label, ctx, onSave, takes, children }: { of: Typed<"Post" | "Comment" | "Message">; text: string; label: string; ctx: Context; onSave: (text: string) => Promise<unknown>; takes?: { warning: string; confirm: string }; children?: ReactNode }) {
  const { client, groupId, userId, data, write } = ctx;
  const [draft, setDraft] = useState<string | undefined>();
  const [asking, setAsking] = useState(false);
  const mine = of.author === userId && !ctx.reads;
  const remove = () => {
    setAsking(false);
    void write.run(() => client.core.deleteObject(groupId, of.id));
  };

  if (draft !== undefined) {
    const save = async (e: FormEvent) => {
      e.preventDefault();
      if (await write.run(() => onSave(draft.trim()))) setDraft(undefined);
    };
    return (
      <form className="compose" onSubmit={save}>
        <textarea value={draft} onChange={(e) => setDraft(e.target.value)} rows={3} aria-label={label} autoFocus />
        <span className="actions">
          <button type="submit" disabled={write.busy || !draft.trim()}>
            Save
          </button>
          <button type="button" onClick={() => setDraft(undefined)}>
            Cancel
          </button>
        </span>
      </form>
    );
  }
  return (
    <>
      {text && <p className="text">{text}</p>}
      {children}
      <Byline of={of} data={data}>
        {mine && (
          <>
            {" · "}
            <button type="button" className="link" onClick={() => setDraft(text)} disabled={write.busy}>
              Edit
            </button>
            {" · "}
            <button type="button" className="link" onClick={() => (takes ? setAsking(true) : remove())} disabled={write.busy}>
              Delete
            </button>
          </>
        )}
      </Byline>
      {asking && takes && (
        <p className="actions" role="alert">
          {takes.warning}
          <button type="button" onClick={remove} disabled={write.busy}>
            {takes.confirm}
          </button>
          <button type="button" className="link" onClick={() => setAsking(false)}>
            Keep
          </button>
        </p>
      )}
    </>
  );
}

/**
 * A photo: its thumbnail, which travels inside the object, and on a press
 * the full size, which the core fetches and decrypts. The full image is
 * held as a Blob URL for as long as it is shown.
 */
export function Photo({ photo, ctx, large }: { photo: Typed<"Photo">; ctx: Pick<Context, "client" | "groupId">; large?: boolean }) {
  const { client, groupId } = ctx;
  const { caption, thumbnail, full, width, height } = photo.body.fields;
  const [open, setOpen] = useState(large === true);
  const [url, setUrl] = useState<string | undefined>();
  const [error, setError] = useState<string | undefined>();

  useEffect(() => {
    if (!open || !full) return;
    let gone = false;
    let made: string | undefined;
    client.core.downloadFile(groupId, photo.id, full).then(
      (bytes) => {
        if (gone) return;
        made = URL.createObjectURL(new Blob([bytes as Uint8Array<ArrayBuffer>], { type: imageType(bytes) }));
        setUrl(made);
        setError(undefined);
      },
      (e: unknown) => {
        if (!gone && !isClientClosed(e)) setError(describeError(e));
      },
    );
    return () => {
      gone = true;
      if (made) URL.revokeObjectURL(made);
      setUrl(undefined);
    };
    // The file of a photo never changes (06-object-types.md): its slot's hash names it.
  }, [open, client, groupId, photo.id, full?.sha256.join()]);

  const alt = caption || "Photo";
  const small = inlineImage(thumbnail);
  const image = <img src={open && url ? url : small} alt={alt} width={open && url ? undefined : width} height={open && url ? undefined : height} className={open && url ? "photo-full" : "photo-thumb"} />;
  if (large) {
    return (
      <figure className="photo">
        {small || url ? image : <span className="photo-none">{alt}</span>}
        {error && <figcaption className="notice-error">{error}</figcaption>}
      </figure>
    );
  }
  return (
    <figure className="photo">
      <button type="button" className="photo-open" onClick={() => setOpen(!open)} aria-expanded={open} aria-label={open ? `Show ${alt} small` : `Show ${alt} full size`} disabled={!full}>
        {small || (open && url) ? image : <span className="photo-none">{alt}</span>}
      </button>
      {caption && <figcaption className="meta">{caption}</figcaption>}
      {open && !url && !error && full && <figcaption className="meta">Fetching the full size…</figcaption>}
      {error && <figcaption className="notice-error">{error}</figcaption>}
    </figure>
  );
}

/** The photos under an object, oldest first; or the ones the core named, in its order. */
export function Photos({ of, ids, ctx }: { of: string; ids?: string[]; ctx: Context }) {
  const photos = ids ? ids.flatMap((id) => ctx.data.one(id, "Photo") ?? []) : ctx.data.children(of, "Photo");
  if (photos.length === 0) return null;
  return (
    <div className="photos">
      {photos.map((p) => (
        <Photo key={p.id} photo={p} ctx={ctx} />
      ))}
    </div>
  );
}

/**
 * The platform's picker for images. What was chosen is the form's until
 * it is sent; a new `round` empties the picker.
 */
export function PickPhotos({ label, onPick, disabled, round = 0 }: { label: string; onPick: (files: File[]) => void; disabled?: boolean; round?: number }) {
  return (
    <label className="pick">
      {label}
      <input key={round} type="file" accept="image/*" multiple onChange={(e) => onPick([...(e.target.files ?? [])])} disabled={disabled} />
    </label>
  );
}

/** The reactions on offer; anything a member's device sent is shown, whatever it is. */
export const EMOJI = ["👍", "❤️", "😂", "🎉", "😮", "😢"];

/**
 * The reactions under an object, and the user's own: one per person per
 * target, so choosing another changes it and choosing it again takes it
 * back. Each is shown with whose it is; where the core counted them per
 * emoji (a post in the timeline), its counts are what is shown, with who
 * reacted behind each.
 */
export function Reactions({ of, counts, ctx }: { of: string; counts?: ReactionCount[]; ctx: Context }) {
  const { client, groupId, userId, data, write } = ctx;
  const reactions = data.children(of, "Reaction");
  const mine = reactions.find((r) => r.author === userId);
  const react = (emoji: string) => void write.run(() => (mine?.body.fields.emoji === emoji ? client.core.deleteObject(groupId, mine.id) : client.core.createObject(groupId, of, body("Reaction", { emoji }))));
  const who = (emoji: string) =>
    reactions
      .filter((r) => r.body.fields.emoji === emoji)
      .map((r) => data.nameOf(r.author))
      .join(", ");
  return (
    <div className="reactions">
      {counts
        ? counts.length > 0 && (
            <ul className="reacted" aria-label="Reactions">
              {counts.map((c) => (
                <li key={c.emoji} className={c.mine ? "mine" : ""} title={who(c.emoji)}>
                  {c.emoji} <span className="meta">{c.count}</span>
                </li>
              ))}
            </ul>
          )
        : reactions.length > 0 && (
            <ul className="reacted" aria-label="Reactions">
              {reactions.map((r) => (
                <li key={r.id} className={r.pending ? "pending" : ""}>
                  {r.body.fields.emoji} <span className="meta">{data.nameOf(r.author)}</span>
                </li>
              ))}
            </ul>
          )}
      {!ctx.reads && (
        <span className="react" role="group" aria-label="React">
          {EMOJI.map((emoji) => (
            <button key={emoji} type="button" className="emoji" aria-pressed={mine?.body.fields.emoji === emoji} aria-label={`React with ${emoji}`} onClick={() => react(emoji)} disabled={write.busy}>
              {emoji}
            </button>
          ))}
        </span>
      )}
    </div>
  );
}

/** The comments under an object, oldest first (or the ones the core named, in its order), and a line to add one. */
export function Comments({ of, ids, ctx }: { of: string; ids?: string[]; ctx: Context }) {
  const { client, groupId, data, write } = ctx;
  const comments = ids ? ids.flatMap((id) => data.one(id, "Comment") ?? []) : data.children(of, "Comment");
  const [text, setText] = useState("");
  const add = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = text.trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.createObject(groupId, of, body("Comment", { text: trimmed })))) setText("");
  };
  return (
    <div className="comments">
      {comments.length > 0 && (
        <ul aria-label="Comments">
          {comments.map((c) => (
            <li key={c.id} className={c.pending ? "pending" : ""}>
              <Text of={c} text={c.body.fields.text} label="Edit the comment" ctx={ctx} onSave={(changed) => client.core.editObject(groupId, c.id, body("Comment", { text: changed }))} />
            </li>
          ))}
        </ul>
      )}
      {!ctx.reads && (
        <form className="row" onSubmit={add}>
          <input value={text} onChange={(e) => setText(e.target.value)} placeholder="Write a comment" aria-label="Write a comment" disabled={write.busy} />
          <button type="submit" disabled={write.busy || !text.trim()}>
            Comment
          </button>
        </form>
      )}
    </div>
  );
}
