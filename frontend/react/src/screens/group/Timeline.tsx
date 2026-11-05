import { type FormEvent, useState } from "react";
import { body } from "../../core/objects";
import type { SectionProps } from "./data";
import { Comments, Photos, Reactions, Text } from "./parts";

/**
 * A group's timeline: its posts, newest first, each with its photos, its
 * comments and its reactions; compose; edit and delete on one's own. The
 * activity of the other sections, collapsed, is the core's projection and
 * joins the posts when the core has it.
 */
export function Timeline(ctx: SectionProps) {
  const { client, groupId, data, write } = ctx;
  const posts = data.all("Post").reverse();
  const [text, setText] = useState("");
  const [invite, setInvite] = useState<string | undefined>();
  const busy = write.busy;

  const compose = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = text.trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.createObject(groupId, undefined, body("Post", { text: trimmed })))) setText("");
  };

  const makeInvite = () =>
    void write.run(async () => {
      const link = await client.core.createInvite(groupId, "member", 0, 0);
      setInvite(window.location.origin + link);
    });

  return (
    <>
      <p className="actions">
        <button type="button" onClick={makeInvite} disabled={busy}>
          Invite someone
        </button>
        {invite && (
          <span className="invite">
            <code>{invite}</code> (share it; the part after # never reaches the server)
          </span>
        )}
      </p>
      <form className="compose" onSubmit={compose}>
        <textarea value={text} onChange={(e) => setText(e.target.value)} placeholder="Write a post" aria-label="Write a post" rows={3} disabled={busy} />
        <button type="submit" disabled={busy || !text.trim()}>
          Post
        </button>
      </form>
      {posts.length === 0 ? (
        <p className="notice">Nothing posted yet.</p>
      ) : (
        <ul className="posts">
          {posts.map((p) => (
            <li key={p.id} className={p.pending ? "pending" : ""}>
              <Text of={p} text={p.body.fields.text} label="Edit the post" ctx={ctx} onSave={(changed) => client.core.editObject(groupId, p.id, body("Post", { text: changed }))}>
                <Photos of={p.id} ctx={ctx} />
              </Text>
              <Reactions of={p.id} ctx={ctx} />
              <Comments of={p.id} ctx={ctx} />
            </li>
          ))}
        </ul>
      )}
    </>
  );
}
