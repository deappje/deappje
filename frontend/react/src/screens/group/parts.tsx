import { type FormEvent, type ReactNode, useEffect, useState } from "react";
import { asCoreError, describeError, isClientClosed, type ReactionCount } from "../../core";
import { body, type FileRef, type Typed } from "../../core/objects";
import { keepFile } from "../../media/kept";
import { inlineImage, shownType } from "../../media/show";
import type { SectionProps } from "./data";

// What several sections draw the same way: who wrote something and when,
// a text its author may change, the photos, comments and reactions under
// an object.

export function when(ms: number): string {
  return new Date(ms).toLocaleString();
}

type Context = Pick<SectionProps, "client" | "groupId" | "userId" | "data" | "write" | "reads" | "sync">;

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
 * A file of an object, fetched and decrypted by the core and held as a
 * Blob URL for as long as it is wanted. The bucket lets a file go after a
 * while: a download that says it is gone asks the group's devices for it
 * (`requestFile`), and when a sync says one of them put it back
 * (`sync.answered`), it is fetched again.
 */
export function useFile(ctx: Pick<SectionProps, "client" | "groupId" | "sync">, objectId: string, file: FileRef | undefined, wanted: boolean): { url: string | undefined; type: string; state: "idle" | "fetching" | "asked" | "lost" | "failed"; error: string | undefined } {
  const { client, groupId, sync } = ctx;
  const [found, setFound] = useState<{ url: string; type: string } | undefined>();
  const [state, setState] = useState<"idle" | "fetching" | "asked" | "lost" | "failed">("idle");
  const [error, setError] = useState<string | undefined>();
  const answer = sync.answered.get(objectId);
  // The file of a slot never changes without its hash changing: the hash names what to fetch.
  const hash = file?.sha256.join();

  useEffect(() => {
    if (!wanted || !file) return;
    let gone = false;
    let made: string | undefined;
    setState("fetching");
    client.core.downloadFile(groupId, objectId, file).then(
      (bytes) => {
        if (gone) return;
        keepFile(client.core, groupId, objectId, file, bytes);
        const type = shownType(file.media_type, bytes);
        made = URL.createObjectURL(new Blob([bytes as Uint8Array<ArrayBuffer>], { type }));
        setFound({ url: made, type });
        setState("idle");
        setError(undefined);
      },
      async (e: unknown) => {
        if (gone || isClientClosed(e)) return;
        const core = asCoreError(e);
        if (core?.kind !== "api" || core.code !== "not_found") {
          setState("failed");
          return setError(describeError(e));
        }
        // The bucket let it go. Asked for, a device that still holds it puts it back; answered already, that is the answer.
        if (answer === false) return setState("lost");
        const asked = await client.core.requestFile(groupId, objectId).catch(() => false);
        if (!gone) setState(asked ? "asked" : "lost");
      },
    );
    return () => {
      gone = true;
      if (made) URL.revokeObjectURL(made);
      setFound(undefined);
    };
  }, [wanted, client, groupId, objectId, hash, answer]);

  return { url: found?.url, type: found?.type ?? "", state, error };
}

/** What a file's state says to the person, when it is not simply there. */
export function fileNote(state: "idle" | "fetching" | "asked" | "lost" | "failed", error: string | undefined): string | undefined {
  if (state === "fetching") return "Fetching the file…";
  if (state === "asked") return "The server no longer has this file. The group's devices were asked for it: it shows here when one of them puts it back.";
  if (state === "lost") return "The server no longer has this file, and no device of the group holds it any more.";
  if (state === "failed") return error;
  return undefined;
}

/**
 * A photo: its thumbnail, which travels inside the object, and on a press
 * the full size, which the core fetches and decrypts (`useFile`).
 */
export function Photo({ photo, ctx, large }: { photo: Typed<"Photo">; ctx: Pick<Context, "client" | "groupId" | "sync">; large?: boolean }) {
  const { caption, thumbnail, full, width, height } = photo.body.fields;
  const [open, setOpen] = useState(large === true);
  const { url, state, error } = useFile(ctx, photo.id, full, open);
  const note = open ? fileNote(state, error) : undefined;

  const alt = caption || "Photo";
  const small = inlineImage(thumbnail);
  const image = <img src={open && url ? url : small} alt={alt} width={open && url ? undefined : width} height={open && url ? undefined : height} className={open && url ? "photo-full" : "photo-thumb"} />;
  if (large) {
    return (
      <figure className="photo">
        {small || url ? image : <span className="photo-none">{alt}</span>}
        {note && <figcaption className={state === "fetching" ? "meta" : "notice-error"}>{note}</figcaption>}
      </figure>
    );
  }
  return (
    <figure className="photo">
      <button type="button" className="photo-open" onClick={() => setOpen(!open)} aria-expanded={open} aria-label={open ? `Show ${alt} small` : `Show ${alt} full size`} disabled={!full}>
        {small || (open && url) ? image : <span className="photo-none">{alt}</span>}
      </button>
      {caption && <figcaption className="meta">{caption}</figcaption>}
      {note && <figcaption className={state === "fetching" ? "meta" : "notice-error"}>{note}</figcaption>}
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
