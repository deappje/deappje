import { type FormEvent, useState } from "react";
import type { ObjectView, TimelineEntry, TimelineKind } from "../../core";
import { body, isType } from "../../core/objects";
import { createWithPhotos } from "../../media/attach";
import { useRaster } from "../../media/platform";
import { uploadQuality } from "../../media/quality";
import { inlineImage } from "../../media/show";
import { useLinkClick } from "../../router";
import { useDerived } from "../use";
import { leadsTo, sentence } from "./activity";
import type { SectionProps } from "./data";
import { Comments, Photos, PickPhotos, Reactions, Text, when } from "./parts";

/** What the timeline can be narrowed to: the kinds of entry each choice keeps. None is every kind. */
const FILTERS: { key: string; label: string; kinds: TimelineKind[] }[] = [
  { key: "", label: "Everything", kinds: [] },
  { key: "posts", label: "Posts", kinds: ["post"] },
  { key: "photos", label: "Photos", kinds: ["photo_added", "album_created"] },
  { key: "chat", label: "Chat", kinds: ["message_sent", "thread_reply"] },
  { key: "lists", label: "Lists", kinds: ["list_created", "todo_added", "todo_ticked"] },
  { key: "notes", label: "Notes", kinds: ["note_created", "note_edited"] },
  { key: "calendar", label: "Calendar", kinds: ["event_created"] },
  { key: "polls", label: "Polls", kinds: ["poll_started", "voted"] },
  { key: "money", label: "Money", kinds: ["pool_created", "expense_added", "settled"] },
  { key: "places", label: "Recommendations", kinds: ["venue_added"] },
  { key: "talk", label: "Comments and reactions", kinds: ["commented", "reacted"] },
];

/** How many entries a page of the timeline is. */
export const PAGE = 20;

/** The filter a person chose for a group's timeline on this browser. */
function keptFilter(groupId: string): string {
  try {
    const kept = localStorage.getItem(`deappje.timeline.${groupId}`) ?? "";
    return FILTERS.some((f) => f.key === kept) ? kept : "";
  } catch {
    return "";
  }
}

function keepFilter(groupId: string, key: string): void {
  try {
    if (key) localStorage.setItem(`deappje.timeline.${groupId}`, key);
    else localStorage.removeItem(`deappje.timeline.${groupId}`);
  } catch {
    // Not kept: the timeline shows everything next time.
  }
}

/**
 * A group's timeline, as the core projects it (`timeline()`): its posts,
 * each with its photos, comments and reactions, between everything else
 * that happened, folded into lines ("Anna added 12 photos to Summer") that
 * lead to what they are about; newest first, a page at a time, narrowed to
 * a kind where the person chooses. What happened in a subgroup the device
 * holds stands among it, named as that subgroup's. Compose; edit and
 * delete on one's own.
 */
export function Timeline(ctx: SectionProps) {
  const { client, groupId, data, write, base } = ctx;
  const raster = useRaster();
  const onLink = useLinkClick();
  const [text, setText] = useState("");
  const [files, setFiles] = useState<File[]>([]);
  const [round, setRound] = useState(0);
  const [filter, setFilter] = useState(() => keptFilter(groupId));
  const [shown, setShown] = useState(PAGE);
  const busy = write.busy;
  const kinds = FILTERS.find((f) => f.key === filter)?.kinds ?? [];

  const timeline = useDerived(async () => {
    // One more than is shown says whether there is more to show.
    const entries = await client.core.timeline(groupId, kinds, 0, shown + 1);
    // What a subgroup's entry is about is that subgroup's: read from it, since this group's objects do not hold it.
    const elsewhere = new Map<string, ObjectView>();
    await Promise.all(
      entries
        .filter((e) => e.group_id !== groupId)
        .flatMap((e) => [e.object_ids[0], e.subject_id, ...e.photo_ids].flatMap((id) => (id ? [[e.group_id, id]] : [])))
        .map(async ([group, id]) => {
          const found = await client.core.readObject(group, id);
          if (found) elsewhere.set(id, found);
        }),
    );
    return { entries, elsewhere };
  }, [client, groupId, data, filter, shown]);
  const entries = timeline.value?.entries.slice(0, shown) ?? [];
  const more = (timeline.value?.entries.length ?? 0) > shown;
  const find = (entry: TimelineEntry) => (id: string | undefined) => (entry.group_id === groupId ? data.get(id) : id === undefined ? undefined : timeline.value?.elsewhere.get(id));

  const compose = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = text.trim();
    if (!trimmed && files.length === 0) return;
    if (await write.run(() => createWithPhotos(client.core, groupId, undefined, body("Post", { text: trimmed }), files, uploadQuality(groupId), raster))) {
      setText("");
      setFiles([]);
      setRound(round + 1);
    }
  };

  const choose = (key: string) => {
    keepFilter(groupId, key);
    setFilter(key);
    setShown(PAGE);
  };

  /** Where an entry happened, when it is not this group: the subgroup, by its name. */
  const place = (entry: TimelineEntry) => {
    if (entry.group_id === groupId) return null;
    const name = data.subgroups.find((s) => s.id === entry.group_id)?.name ?? "a subgroup";
    return (
      <>
        {" · in "}
        <a href={`/g/${entry.group_id}`} onClick={onLink}>
          {name}
        </a>
      </>
    );
  };

  const post = (entry: TimelineEntry) => {
    const id = entry.object_ids[0];
    if (entry.group_id === groupId) {
      const p = data.one(id, "Post");
      // The group is read before its timeline: a post that arrived between the two shows at the next read.
      if (!p) return null;
      return (
        <li key={id} className={p.pending ? "post pending" : "post"} data-kind="post">
          <Text of={p} text={p.body.fields.text} label="Edit the post" ctx={ctx} onSave={(changed) => client.core.editObject(groupId, p.id, body("Post", { text: changed }))}>
            <Photos of={p.id} ids={entry.photo_ids} ctx={ctx} />
          </Text>
          <Reactions of={p.id} counts={entry.reactions} ctx={ctx} />
          <Comments of={p.id} ids={entry.comment_ids} ctx={ctx} />
        </li>
      );
    }
    // A subgroup's post: shown here as it stands, answered where it lives.
    const p = find(entry)(id);
    if (!p || !isType(p, "Post")) return null;
    const comments = entry.comment_ids.length;
    return (
      <li key={`${entry.group_id}/${id}`} className="post" data-kind="post">
        {p.body.fields.text && <p className="text">{p.body.fields.text}</p>}
        {entry.photo_ids.length > 0 && (
          <div className="photos">
            {entry.photo_ids.map((photo) => {
              const found = find(entry)(photo);
              const small = found && isType(found, "Photo") ? inlineImage(found.body.fields.thumbnail) : undefined;
              return small ? <img key={photo} src={small} alt={(found && isType(found, "Photo") && found.body.fields.caption) || "Photo"} className="photo-thumb" /> : null;
            })}
          </div>
        )}
        {entry.reactions.length > 0 && (
          <ul className="reacted" aria-label="Reactions">
            {entry.reactions.map((c) => (
              <li key={c.emoji} className={c.mine ? "mine" : ""}>
                {c.emoji} <span className="meta">{c.count}</span>
              </li>
            ))}
          </ul>
        )}
        <p className="meta">
          {entry.actor ? data.nameOf(entry.actor) : "Someone"} · {when(entry.at_ms)}
          {entry.edited && " (edited)"}
          {comments > 0 && ` · ${comments === 1 ? "a comment" : `${comments} comments`}`}
          {place(entry)}
        </p>
      </li>
    );
  };

  const activity = (entry: TimelineEntry) => {
    const words = sentence(entry, entry.actor ? data.nameOf(entry.actor) : "Someone", find(entry));
    const path = leadsTo(entry, find(entry));
    return (
      <li key={`${entry.group_id}/${entry.kind}/${entry.object_ids[0]}`} className="activity" data-kind={entry.kind}>
        <a href={`/g/${entry.group_id}${path}`} onClick={onLink}>
          {words}
        </a>
        <span className="meta">
          {when(entry.at_ms)}
          {place(entry)}
        </span>
      </li>
    );
  };

  return (
    <>
      {!ctx.reads && (
        <form className="compose" onSubmit={compose}>
          <textarea value={text} onChange={(e) => setText(e.target.value)} placeholder="Write a post" aria-label="Write a post" rows={3} disabled={busy} />
          <span className="actions">
            <PickPhotos label="Photos" onPick={setFiles} disabled={busy} round={round} />
            <button type="submit" disabled={busy || (!text.trim() && files.length === 0)}>
              Post
            </button>
          </span>
        </form>
      )}
      <label className="quality">
        Show
        <select value={filter} onChange={(e) => choose(e.target.value)}>
          {FILTERS.map((f) => (
            <option key={f.key} value={f.key}>
              {f.label}
            </option>
          ))}
        </select>
      </label>
      {timeline.error && <p className="notice-error">{timeline.error}</p>}
      {timeline.value === undefined ? (
        <p className="notice">Loading…</p>
      ) : entries.length === 0 ? (
        <p className="notice">{filter ? "Nothing of this kind yet." : "Nothing posted yet."}</p>
      ) : (
        <ul className="posts" aria-label="Timeline">
          {entries.map((entry) => (entry.kind === "post" ? post(entry) : activity(entry)))}
        </ul>
      )}
      {more && (
        <p className="actions">
          <button type="button" className="link" onClick={() => setShown(shown + PAGE)}>
            Show older
          </button>
        </p>
      )}
    </>
  );
}
