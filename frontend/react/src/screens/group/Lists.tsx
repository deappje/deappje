import { type FormEvent, useState } from "react";
import { body, type Fields, type Typed } from "../../core/objects";
import { navigate, useLinkClick } from "../../router";
import type { SectionProps } from "./data";
import { dayOf, dayTitle, dayValue } from "./dates";

/** A list's items in the order their `pos` gives; two at one position keep a steady order by id. */
function ordered(items: Typed<"TodoItem">[]): Typed<"TodoItem">[] {
  return [...items].sort((a, b) => a.body.fields.pos - b.body.fields.pos || (a.id < b.id ? -1 : 1));
}

/**
 * A group's todo lists, and one list at its own path: its items in `pos`
 * order, each with its tick, who does it and when it is due. A move
 * writes one item's `pos`, between its new neighbours, so it cannot
 * duplicate (06-object-types.md, type 21).
 */
export function Lists(ctx: SectionProps) {
  const onLink = useLinkClick();
  if (ctx.rest.length === 0) return <AllLists {...ctx} />;
  const list = ctx.data.one(ctx.rest[0], "TodoList");
  if (!list) {
    return (
      <p className="notice">
        This list is not here (any more).{" "}
        <a href={`${ctx.base}/lists`} onClick={onLink}>
          Back to the lists
        </a>
      </p>
    );
  }
  return <OneList ctx={ctx} list={list} />;
}

function AllLists({ client, groupId, data, write, base, reads }: SectionProps) {
  const onLink = useLinkClick();
  const lists = data.all("TodoList");
  const [title, setTitle] = useState("");

  const create = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = title.trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.createObject(groupId, undefined, body("TodoList", { title: trimmed })))) setTitle("");
  };

  return (
    <>
      {lists.length === 0 ? (
        <p className="notice">No lists yet.</p>
      ) : (
        <ul className="list">
          {lists.map((l) => (
            <li key={l.id} className={l.pending ? "pending" : ""}>
              <a href={`${base}/lists/${l.id}`} onClick={onLink}>
                {l.body.fields.title}
              </a>
            </li>
          ))}
        </ul>
      )}
      {!reads && (
        <form className="row" onSubmit={create}>
          <input value={title} onChange={(e) => setTitle(e.target.value)} placeholder="A new list's title" aria-label="A new list's title" disabled={write.busy} />
          <button type="submit" disabled={write.busy || !title.trim()}>
            Create
          </button>
        </form>
      )}
    </>
  );
}

function OneList({ ctx, list }: { ctx: SectionProps; list: Typed<"TodoList"> }) {
  const { client, groupId, data, write, base, reads } = ctx;
  const onLink = useLinkClick();
  const items = ordered(data.children(list.id, "TodoItem"));
  const [text, setText] = useState("");
  const [renaming, setRenaming] = useState<{ id: string; text: string } | undefined>();
  const busy = write.busy;

  const rename = async (e: FormEvent) => {
    e.preventDefault();
    const item = items.find((i) => i.id === renaming?.id);
    if (!item || !renaming?.text.trim()) return;
    if (await write.run(() => client.core.editObject(groupId, item.id, body("TodoItem", { ...item.body.fields, text: renaming.text.trim() })))) setRenaming(undefined);
  };

  const change = (item: Typed<"TodoItem">, fields: Partial<Fields["TodoItem"]>) => void write.run(() => client.core.editObject(groupId, item.id, body("TodoItem", { ...item.body.fields, ...fields })));

  /** Moves the item at `from` to sit at `to`: a position between the neighbours it gets there. */
  const move = (from: number, to: number) => {
    const others = items.filter((_, i) => i !== from);
    const before = others[to - 1]?.body.fields.pos;
    const after = others[to]?.body.fields.pos;
    const pos = before === undefined ? (after ?? 0) - 1 : after === undefined ? before + 1 : (before + after) / 2;
    change(items[from], { pos });
  };

  const add = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = text.trim();
    if (!trimmed) return;
    const last = items[items.length - 1]?.body.fields.pos ?? 0;
    if (await write.run(() => client.core.createObject(groupId, list.id, body("TodoItem", { text: trimmed, done: false, pos: last + 1 })))) setText("");
  };

  const remove = async () => {
    if (await write.run(() => client.core.deleteObject(groupId, list.id))) navigate(`${base}/lists`, true);
  };

  return (
    <>
      <p className="meta">
        <a href={`${base}/lists`} onClick={onLink}>
          Lists
        </a>
      </p>
      <h3>{list.body.fields.title}</h3>
      {items.length === 0 ? (
        <p className="notice">Nothing on this list yet.</p>
      ) : (
        <ol className="todo">
          {items.map((item, i) => {
            const f = item.body.fields;
            return (
              <li key={item.id} className={item.pending ? "pending" : ""}>
                {renaming?.id === item.id ? (
                  <form className="row" onSubmit={rename}>
                    <input value={renaming.text} onChange={(e) => setRenaming({ id: item.id, text: e.target.value })} aria-label={`What ${f.text} says`} autoFocus />
                    <button type="submit" disabled={busy || !renaming.text.trim()}>
                      Save
                    </button>
                    <button type="button" className="link" onClick={() => setRenaming(undefined)}>
                      Cancel
                    </button>
                  </form>
                ) : (
                  <label className={f.done ? "tick done" : "tick"}>
                    <input type="checkbox" checked={f.done} onChange={() => change(item, { done: !f.done })} disabled={busy || reads} />
                    {f.text}
                  </label>
                )}
                {reads ? (
                  <span className="meta">{[f.assignee && data.nameOf(f.assignee), f.due !== undefined && `due ${dayTitle(dayValue(f.due))}`].filter(Boolean).join(" · ")}</span>
                ) : (
                  <span className="actions">
                    <select value={f.assignee ?? ""} onChange={(e) => change(item, { assignee: e.target.value || undefined })} aria-label={`Who does ${f.text}`} disabled={busy}>
                      <option value="">Nobody</option>
                      {/* Someone who has left stays named on what they were given. */}
                      {f.assignee && !data.people.some((p) => p.id === f.assignee) && <option value={f.assignee}>{data.nameOf(f.assignee)}</option>}
                      {data.people.map((p) => (
                        <option key={p.id} value={p.id}>
                          {p.name}
                        </option>
                      ))}
                    </select>
                    <input type="date" value={dayValue(f.due)} onChange={(e) => change(item, { due: dayOf(e.target.value) })} aria-label={`When ${f.text} is due`} disabled={busy} />
                    <button type="button" className="link" onClick={() => setRenaming({ id: item.id, text: f.text })} aria-label={`Edit ${f.text}`} disabled={busy}>
                      Edit
                    </button>
                    <button type="button" className="link" onClick={() => move(i, i - 1)} aria-label={`Move ${f.text} up`} disabled={busy || i === 0}>
                      Up
                    </button>
                    <button type="button" className="link" onClick={() => move(i, i + 1)} aria-label={`Move ${f.text} down`} disabled={busy || i === items.length - 1}>
                      Down
                    </button>
                    <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, item.id))} aria-label={`Delete ${f.text}`} disabled={busy}>
                      Delete
                    </button>
                  </span>
                )}
              </li>
            );
          })}
        </ol>
      )}
      {!reads && (
        <>
          <form className="row" onSubmit={add}>
            <input value={text} onChange={(e) => setText(e.target.value)} placeholder="A new item" aria-label="A new item" disabled={busy} />
            <button type="submit" disabled={busy || !text.trim()}>
              Add
            </button>
          </form>
          <p className="actions">
            <button type="button" className="link" onClick={() => void remove()} disabled={busy}>
              Delete the list
            </button>
          </p>
        </>
      )}
    </>
  );
}
