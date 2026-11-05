import { type FormEvent, useCallback, useEffect, useRef, useState } from "react";
import { describeError, isClientClosed } from "../../core";
import { body, type Typed } from "../../core/objects";
import { navigate, useLinkClick } from "../../router";
import type { SectionProps } from "./data";

/** A group's notes by title, and one note in its editor at its own path. */
export function Notes(ctx: SectionProps) {
  const onLink = useLinkClick();
  if (ctx.rest.length === 0) return <AllNotes {...ctx} />;
  const note = ctx.data.one(ctx.rest[0], "Note");
  if (!note) {
    return (
      <p className="notice">
        This note is not here (any more).{" "}
        <a href={`${ctx.base}/notes`} onClick={onLink}>
          Back to the notes
        </a>
      </p>
    );
  }
  // Keyed by the note: another note is another editing session.
  return <Editor key={note.id} ctx={ctx} note={note} />;
}

function AllNotes({ client, groupId, data, write, base, reads }: SectionProps) {
  const onLink = useLinkClick();
  const notes = data.all("Note").sort((a, b) => a.body.fields.title.localeCompare(b.body.fields.title));
  const [title, setTitle] = useState("");

  const create = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = title.trim();
    if (!trimmed) return;
    let id: string | undefined;
    const created = await write.run(async () => {
      id = await client.core.createObject(groupId, undefined, body("Note", { title: trimmed }));
    });
    if (created && id) navigate(`${base}/notes/${id}`);
  };

  return (
    <>
      {notes.length === 0 ? (
        <p className="notice">No notes yet.</p>
      ) : (
        <ul className="list">
          {notes.map((n) => (
            <li key={n.id} className={n.pending ? "pending" : ""}>
              <a href={`${base}/notes/${n.id}`} onClick={onLink}>
                {n.body.fields.title || "Untitled"}
              </a>
            </li>
          ))}
        </ul>
      )}
      {!reads && (
        <form className="row" onSubmit={create}>
          <input value={title} onChange={(e) => setTitle(e.target.value)} placeholder="A new note's title" aria-label="A new note's title" disabled={write.busy} />
          <button type="submit" disabled={write.busy || !title.trim()}>
            Create
          </button>
        </form>
      )}
    </>
  );
}

/**
 * A note's editor. The body is the core's: `readNote` combines the note's
 * updates, `saveNote` ends an editing session with the whole text and
 * writes what changed. The core compares that text with the note as the
 * device holds it at that moment, so a session must end before the device
 * learns of anyone else's edit: the editor saves before every sync and
 * when it is left, and the two then merge in the core. Only text typed
 * while a sync was bringing someone's change cannot be merged that way;
 * the editor says so and lets the person choose.
 */
function Editor({ ctx, note }: { ctx: SectionProps; note: Typed<"Note"> }) {
  const { client, groupId, data, write, sync, base, reads } = ctx;
  const onLink = useLinkClick();
  // `held` is the body as the core last answered it and the editor took it; `text` is what is in the
  // editor; `theirs` is the body after someone's change came in under text of the person's own.
  // `live` is the same three as they are this instant, between two renders: what a save decides on.
  const [held, showHeld] = useState<string | undefined>();
  const [text, showText] = useState("");
  const [theirs, showTheirs] = useState<string | undefined>();
  const [error, setError] = useState<string | undefined>();
  const [title, setTitle] = useState<string | undefined>();
  const live = useRef<{ held: string | undefined; text: string; theirs: string | undefined }>({ held: undefined, text: "", theirs: undefined });

  const setText = (value: string) => {
    live.current.text = value;
    showText(value);
  };
  /** The editor shows the note as the core has it: nothing of the person's own is in it. */
  const take = (body: string) => {
    live.current = { held: body, text: body, theirs: undefined };
    showHeld(body);
    showText(body);
    showTheirs(undefined);
  };

  // Read when the note opens and whenever the group was read again: after a sync, after a save.
  useEffect(() => {
    let gone = false;
    client.core.readNote(groupId, note.id).then(
      (current) => {
        if (gone) return;
        const { held, text } = live.current;
        if (held === undefined || text === held) {
          take(current);
        } else if (current !== held) {
          live.current.theirs = current;
          showTheirs(current);
        }
        setError(undefined);
      },
      (e: unknown) => {
        if (!gone && !isClientClosed(e)) setError(describeError(e));
      },
    );
    return () => {
      gone = true;
    };
  }, [client, groupId, note.id, data]);

  /** Ends the editing session: what the editor holds beyond the note is written. */
  const save = useCallback(
    async (overTheirs = false) => {
      const { held, text, theirs } = live.current;
      if (held === undefined || text === held) return;
      // Text typed while someone's change came in is not written unasked: it would undo theirs.
      if (theirs !== undefined && !overTheirs) return;
      // Claimed at once, so a save that overlaps this one finds nothing left to write.
      live.current.held = text;
      live.current.theirs = undefined;
      try {
        await client.core.saveNote(groupId, note.id, text);
      } catch (e) {
        // Not written: the text is still the person's own, to be saved again.
        if (live.current.held === text) live.current.held = held;
        live.current.theirs = theirs;
        throw e;
      }
      if (live.current.held === text) showHeld(text);
      showTheirs(undefined);
    },
    [client, groupId, note.id],
  );

  useEffect(() => sync.beforeSync(() => save()), [sync.beforeSync, save]);
  // Leaving the editor ends the session too.
  useEffect(() => () => void save().catch(() => {}), [save]);

  const takeTheirs = () => {
    if (theirs !== undefined) take(theirs);
  };

  const rename = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = (title ?? "").trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.editObject(groupId, note.id, body("Note", { title: trimmed })))) setTitle(undefined);
  };

  const remove = async () => {
    // What is in the editor goes with the note.
    live.current.held = undefined;
    if (await write.run(() => client.core.deleteObject(groupId, note.id))) navigate(`${base}/notes`, true);
  };

  const dirty = held !== undefined && text !== held;
  return (
    <>
      <p className="meta">
        <a href={`${base}/notes`} onClick={onLink}>
          Notes
        </a>
      </p>
      {title === undefined ? (
        <h3>{note.body.fields.title || "Untitled"}</h3>
      ) : (
        <form className="row" onSubmit={rename}>
          <input value={title} onChange={(e) => setTitle(e.target.value)} aria-label="The note's title" autoFocus />
          <button type="submit" disabled={write.busy || !title.trim()}>
            Save the title
          </button>
          <button type="button" onClick={() => setTitle(undefined)}>
            Cancel
          </button>
        </form>
      )}
      {error && <p className="notice-error">{error}</p>}
      {theirs !== undefined && (
        <div className="notice-conflict" role="alert">
          <p>This note changed on another device while you were typing. Your text is kept here and not saved: saving it would undo their change.</p>
          <p className="actions">
            <button type="button" onClick={takeTheirs}>
              Take theirs
            </button>
            <button type="button" onClick={() => void write.run(() => save(true))} disabled={write.busy}>
              Keep mine
            </button>
          </p>
        </div>
      )}
      {reads ? (
        // A viewer reads the note: its text, and no editor to change it in.
        <pre className="note" aria-label="The note">
          {text}
        </pre>
      ) : (
        <form
          className="compose"
          onSubmit={(e) => {
            e.preventDefault();
            void write.run(() => save());
          }}
        >
          <textarea className="note" value={text} onChange={(e) => setText(e.target.value)} aria-label="The note" rows={14} disabled={held === undefined} />
          <span className="actions">
            <button type="submit" disabled={write.busy || !dirty || theirs !== undefined}>
              Save
            </button>
            <span className="meta" role="status">
              {held === undefined ? "Opening…" : dirty ? "Not saved yet" : "Saved"}
            </span>
          </span>
        </form>
      )}
      {!reads && (
        <p className="actions">
          <button type="button" className="link" onClick={() => setTitle(note.body.fields.title)} disabled={write.busy}>
            Rename the note
          </button>
          <button type="button" className="link" onClick={() => void remove()} disabled={write.busy}>
            Delete the note
          </button>
        </p>
      )}
    </>
  );
}
