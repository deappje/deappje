import { type FormEvent, useCallback, useEffect, useRef, useState } from "react";
import { describeError, isClientClosed, type NoteSession } from "../../core";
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
 * A note's editor, over the core's sessions. `openNote` answers the text
 * and a session that stands on it; `saveNoteSession` writes the editor's
 * text as an update against what that session stands on, so what someone
 * else changed meanwhile is kept, and answers the merged note as a new
 * session. The rule (core/src/notes.rs, the facade's notes): when the
 * editor still holds what was sent, it shows the answered text and goes on
 * from the answered session; when the person typed while the save ran, it
 * keeps the session it had and saves again. A session not gone on from is
 * closed. Saved on Save, when the field is left, and when the editor is.
 */
function Editor({ ctx, note }: { ctx: SectionProps; note: Typed<"Note"> }) {
  const { client, groupId, data, write, base, reads } = ctx;
  const onLink = useLinkClick();
  // `held` is the text the editor's session stands on; `text` is what is in the editor.
  // `live` is both, and the session, as they are this instant, between two renders: what a save decides on.
  const [held, showHeld] = useState<string | undefined>();
  const [text, showText] = useState("");
  const [error, setError] = useState<string | undefined>();
  const [title, setTitle] = useState<string | undefined>();
  const live = useRef<{ session: string | undefined; held: string | undefined; text: string; saving: Promise<void> | undefined }>({ session: undefined, held: undefined, text: "", saving: undefined });

  const setText = (value: string) => {
    live.current.text = value;
    showText(value);
  };
  const close = (session: string | undefined) => {
    if (session) void client.core.closeNoteSession(session).catch(() => {});
  };
  /** The editor goes on from a session: what it stands on is what the editor shows. */
  const goOn = useCallback(
    (session: NoteSession) => {
      const before = live.current.session;
      live.current = { ...live.current, session: session.session_id, held: session.text, text: session.text };
      showHeld(session.text);
      showText(session.text);
      // The session it had is not gone on from: closed.
      if (before && before !== session.session_id) void client.core.closeNoteSession(before).catch(() => {});
    },
    [client],
  );

  // Opened when the editor is, and again whenever the group was read again while nothing of the
  // person's own is in the editor: what others wrote shows. Text of one's own waits for its save, which merges.
  useEffect(() => {
    if (live.current.session !== undefined && live.current.text !== live.current.held) return;
    let gone = false;
    client.core.openNote(groupId, note.id).then(
      (session) => {
        // Typed meanwhile, or the editor is gone: the session that was opened is not the editor's.
        if (gone || (live.current.session !== undefined && live.current.text !== live.current.held)) return void client.core.closeNoteSession(session.session_id).catch(() => {});
        goOn(session);
        setError(undefined);
      },
      (e: unknown) => {
        if (!gone && !isClientClosed(e)) setError(describeError(e));
      },
    );
    return () => {
      gone = true;
    };
  }, [client, groupId, note.id, data, goOn]);

  /** Saves what the editor holds beyond its session; one save at a time, the next one after it. */
  const save = useCallback((): Promise<void> => {
    const run = async () => {
      const { session, held, text: sent } = live.current;
      if (session === undefined || sent === held) return;
      const answered = await client.core.saveNoteSession(session, sent);
      if (live.current.text === sent) {
        // The editor still holds what was sent: it shows the merged note and goes on from there.
        goOn(answered);
      } else {
        // The person typed while the save ran: the session it was made from stays the editor's, to save again from.
        void client.core.closeNoteSession(answered.session_id).catch(() => {});
      }
    };
    // Sent at once when no save is under way, so what is sent is what the editor held when it was asked.
    const before = live.current.saving;
    const mine: Promise<void> = (before ? before.catch(() => {}).then(run) : run()).finally(() => {
      if (live.current.saving === mine) live.current.saving = undefined;
    });
    live.current.saving = mine;
    return mine;
  }, [client, goOn]);

  // Leaving the editor saves what is in it, and lets go of its session.
  useEffect(
    () => () => {
      if (reads) return void close(live.current.session);
      void save()
        .catch(() => {})
        .then(() => close(live.current.session));
    },
    // The editor is keyed by its note: this runs when it is left.
    [],
  );

  const rename = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = (title ?? "").trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.editObject(groupId, note.id, body("Note", { title: trimmed })))) setTitle(undefined);
  };

  const remove = async () => {
    // What is in the editor goes with the note.
    live.current.text = live.current.held ?? "";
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
          <textarea className="note" value={text} onChange={(e) => setText(e.target.value)} onBlur={() => void save().catch(() => {})} aria-label="The note" rows={14} disabled={held === undefined} />
          <span className="actions">
            <button type="submit" disabled={write.busy || !dirty}>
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
