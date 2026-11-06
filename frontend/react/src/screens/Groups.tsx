import { type FormEvent, useState } from "react";
import type { Client, GroupView } from "../core";
import { useLinkClick } from "../router";
import type { SyncState } from "../sync";
import { Unread } from "./Unread";
import { useRead, useWrite } from "./use";

interface GroupRow extends GroupView {
  /** The profile's name, when the device can read it. */
  name: string | undefined;
  /** What changed in it since this device last looked, as the core counts it. */
  unread: number;
}

/** The group's profile, the first object in every group. */
export async function groupName(client: Client, group: GroupView): Promise<string | undefined> {
  if (!group.holds_keys) return undefined;
  const profile = await client.core.readObject(group.id, client.core.groupProfileId(group.id));
  return profile?.body.type === "GroupProfile" ? profile.body.fields.name : undefined;
}

/** The groups as the list shows them: each subgroup under the group it belongs to, as deep as they go. */
export function nested<T extends GroupView>(groups: T[]): { group: T; depth: number }[] {
  const ids = new Set(groups.map((g) => g.id));
  // A subgroup whose parent the user is not in stands on its own.
  const parentOf = (g: T) => (g.parent_group_id && ids.has(g.parent_group_id) ? g.parent_group_id : undefined);
  const under = (parent: string | undefined, depth: number): { group: T; depth: number }[] => groups.filter((g) => parentOf(g) === parent).flatMap((g) => [{ group: g, depth }, ...under(g.id, depth + 1)]);
  return under(undefined, 0);
}

export function Groups({ client, sync }: { client: Client; sync: SyncState }) {
  const read = useRead(
    sync,
    async (): Promise<{ rows: GroupRow[]; fresh: boolean }> => {
      // The server's list, or what the browser last heard of it when the server cannot be reached.
      const known = await client.core.knownGroups();
      const unread = new Map((await client.core.unreadCounts()).map((u) => [u.group_id, u.total]));
      return { rows: await Promise.all(known.groups.map(async (g) => ({ ...g, name: await groupName(client, g), unread: unread.get(g.id) ?? 0 }))), fresh: known.fresh };
    },
    [client],
  );
  const write = useWrite(sync, read.reload);
  const [name, setName] = useState("");
  const [link, setLink] = useState("");
  const onLink = useLinkClick();
  const groups = read.data?.rows;
  const error = write.error ?? read.error;
  const busy = write.busy;

  const create = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = name.trim();
    if (!trimmed) return;
    const created = await write.run(async () => {
      const id = await client.core.createGroup();
      await client.core.createObject(id, undefined, { type: "GroupProfile", fields: { name: trimmed, description: "", avatar: [], kind: "Group" } });
    });
    if (created) setName("");
  };

  const join = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = link.trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.join(trimmed))) setLink("");
  };

  return (
    <>
      <h1>Groups</h1>
      {error && <p className="notice-error">{error}</p>}
      {read.data?.fresh === false && <p className="notice">As this browser last heard it: the server could not be reached.</p>}
      {groups === undefined ? (
        <p className="notice">Loading…</p>
      ) : groups.length === 0 ? (
        <p className="notice">No groups yet. Create one, or paste an invite link.</p>
      ) : (
        <ul className="list">
          {nested(groups).map(({ group: g, depth }) => (
            <li key={g.id} style={depth > 0 ? { paddingLeft: `${depth * 1.5}rem` } : undefined}>
              <a href={`/g/${g.id}`} onClick={onLink}>
                {g.name ?? <span className="notice">{g.holds_keys ? "Unnamed group" : "Waiting for a member to approve this browser"}</span>}
              </a>
              <Unread count={g.unread} />
              <span className="meta">{[depth > 0 ? "subgroup" : "", g.phase === "holder" ? "" : g.phase === "catching_up" ? "catching up" : g.holds_keys ? "new" : "no key yet"].filter(Boolean).join(" · ")}</span>
            </li>
          ))}
        </ul>
      )}
      <form className="row" onSubmit={create}>
        <input value={name} onChange={(e) => setName(e.target.value)} placeholder="A new group's name" disabled={busy} />
        <button type="submit" disabled={busy || !name.trim()}>
          Create
        </button>
      </form>
      <form className="row" onSubmit={join}>
        <input value={link} onChange={(e) => setLink(e.target.value)} placeholder="Paste an invite link to join" disabled={busy} />
        <button type="submit" disabled={busy || !link.trim()}>
          Join
        </button>
      </form>
    </>
  );
}
