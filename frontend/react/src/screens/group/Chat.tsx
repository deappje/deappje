import { type FormEvent, useState } from "react";
import { body, type Typed } from "../../core/objects";
import { createWithPhotos } from "../../media/attach";
import { useRaster } from "../../media/platform";
import { uploadQuality } from "../../media/quality";
import { useLinkClick } from "../../router";
import type { SectionProps } from "./data";
import { Photos, PickPhotos, Text } from "./parts";

/** The start of a message, for the line above a reply. */
function excerpt(text: string): string {
  const line = text.trim().replace(/\s+/g, " ");
  if (!line) return "a photo";
  return line.length > 80 ? `${line.slice(0, 80)}…` : line;
}

/**
 * A group's chat: its messages, oldest first, each reply under the start
 * of the message it answers; photos; edit and delete on one's own. A reply
 * belongs to the thread of the message it answers: its parent is the
 * thread's first message, `reply_to` the message quoted
 * (06-object-types.md, type 70). So deleting a thread's first message
 * deletes its replies, and the screen says so first.
 */
export function Chat(ctx: SectionProps) {
  const { client, groupId, data, write } = ctx;
  const raster = useRaster();
  const onLink = useLinkClick();
  const messages = data.all("Message");
  const [text, setText] = useState("");
  const [files, setFiles] = useState<File[]>([]);
  const [round, setRound] = useState(0);
  const [replyTo, setReplyTo] = useState<string | undefined>();
  const answered = data.one(replyTo, "Message");
  const busy = write.busy;

  const send = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = text.trim();
    if (!trimmed && files.length === 0) return;
    const thread = answered ? (answered.parent_id ?? answered.id) : undefined;
    const message = body("Message", answered ? { text: trimmed, reply_to: answered.id } : { text: trimmed });
    if (await write.run(() => createWithPhotos(client.core, groupId, thread, message, files, uploadQuality(groupId), raster))) {
      setText("");
      setFiles([]);
      setRound(round + 1);
      setReplyTo(undefined);
    }
  };

  const quoted = (m: Typed<"Message">) => {
    if (!m.body.fields.reply_to) return null;
    const to = data.one(m.body.fields.reply_to, "Message");
    return <p className="reply-to">{to ? `${data.nameOf(to.author)}: ${excerpt(to.body.fields.text)}` : "A message that is gone"}</p>;
  };

  // A subgroup that is a side chat is listed with its parent's chat: a chat for those invited into it.
  const sideChats = data.subgroups.filter((sub) => sub.chat);

  return (
    <>
      {sideChats.length > 0 && (
        <nav className="side-chats" aria-label="Side chats">
          <span className="meta">Side chats:</span>
          {sideChats.map((sub) => (
            <a key={sub.id} href={`/g/${sub.id}/chat`} onClick={onLink}>
              {sub.name ?? "Waiting for approval"}
            </a>
          ))}
        </nav>
      )}
      {messages.length === 0 ? (
        <p className="notice">No messages yet.</p>
      ) : (
        <ol className="messages">
          {messages.map((m) => (
            <li key={m.id} className={m.pending ? "pending" : ""}>
              {quoted(m)}
              <Text
                of={m}
                text={m.body.fields.text}
                label="Edit the message"
                ctx={ctx}
                onSave={(changed) => client.core.editObject(groupId, m.id, body("Message", { ...m.body.fields, text: changed }))}
                // The replies in a thread hang under its first message and go with it.
                takes={data.children(m.id, "Message").length > 0 ? { warning: "The replies to this message are deleted with it.", confirm: "Delete it and its replies" } : undefined}
              >
                <Photos of={m.id} ctx={ctx} />
              </Text>
              {!ctx.reads && (
                <button type="button" className="link" onClick={() => setReplyTo(m.id)} disabled={busy}>
                  Reply
                </button>
              )}
            </li>
          ))}
        </ol>
      )}
      {!ctx.reads && (
        <form className="compose" onSubmit={send}>
          {answered && (
            <p className="reply-to">
              Replying to {data.nameOf(answered.author)}: {excerpt(answered.body.fields.text)}{" "}
              <button type="button" className="link" onClick={() => setReplyTo(undefined)}>
                Cancel the reply
              </button>
            </p>
          )}
          <textarea value={text} onChange={(e) => setText(e.target.value)} placeholder="Write a message" aria-label="Write a message" rows={2} disabled={busy} />
          <span className="actions">
            <PickPhotos label="Photos" onPick={setFiles} disabled={busy} round={round} />
            <button type="submit" disabled={busy || (!text.trim() && files.length === 0)}>
              Send
            </button>
          </span>
        </form>
      )}
    </>
  );
}
