import { type Client, describeError, type GroupView, isClientClosed, type Membership, type ObjectView } from "../../core";
import { type Fields, isType, type Typed, type TypeName } from "../../core/objects";
import type { SyncState } from "../../sync";
import { type Read, useRead, useWrite, type Write } from "../use";

/**
 * A group as its screens draw it: what the core holds of it, read once
 * for every section. Finding an object's children, an object by id or a
 * member's name is a lookup in what the core answered, never a reading of
 * a value; what the core derives (a balance, a tally) is not here.
 */
export class GroupData {
  private readonly byId = new Map<string, ObjectView>();
  private readonly byParent = new Map<string, ObjectView[]>();

  constructor(
    /** The group as the server last described it; absent when it could not be asked, or the user is not in it. */
    readonly group: GroupView | undefined,
    /** The group's members as the server last listed them; absent when it could not be asked. */
    readonly members: Membership[] | undefined,
    /** Why nothing is known of the group's entry and members, if nothing is: the server could not be asked and the device never heard. */
    readonly unreachable: string | undefined,
    /** Whether the group's entry and members are the server's answer of now, or what the device last heard. */
    readonly fresh: boolean,
    /** Every live object the device holds, oldest first. */
    readonly objects: ObjectView[],
    /** The ids of the group's two singletons, as the core derives them: its profile and its general expense pool. */
    private readonly profileId: string,
    readonly generalPoolId: string,
    /** The subgroups of this group the user is in, as the server lists them, each with what its profile says when the device can read it. */
    readonly subgroups: Subgroup[] = [],
    /** The types `objects` was asked for: what a screen may look for in it. */
    private readonly types: readonly TypeName[] = [],
  ) {
    for (const o of objects) {
      this.byId.set(o.id, o);
      if (o.parent_id) {
        const siblings = this.byParent.get(o.parent_id);
        if (siblings) siblings.push(o);
        else this.byParent.set(o.parent_id, [o]);
      }
    }
  }

  /** Whether the objects of these types were read: a screen that needs others waits for the next read. */
  holds(types: readonly TypeName[]): boolean {
    return types.every((t) => this.types.includes(t));
  }

  get(id: string | undefined): ObjectView | undefined {
    return id === undefined ? undefined : this.byId.get(id);
  }

  /** One object, if it is held and of the type. */
  one<T extends TypeName>(id: string | undefined, type: T): Typed<T> | undefined {
    const o = this.get(id);
    return o && isType(o, type) ? o : undefined;
  }

  /** The objects of a type, oldest first. */
  all<T extends TypeName>(type: T): Typed<T>[] {
    return this.objects.filter((o): o is ObjectView & Typed<T> => isType(o, type));
  }

  /** An object's children of a type, oldest first. */
  children<T extends TypeName>(parentId: string, type: T): Typed<T>[] {
    return (this.byParent.get(parentId) ?? []).filter((o): o is ObjectView & Typed<T> => isType(o, type));
  }

  /** The group's profile, the first object in every group. */
  get profile(): Fields["GroupProfile"] | undefined {
    return this.one(this.profileId, "GroupProfile")?.body.fields;
  }

  /** A member's profile: the one member profile that user wrote. */
  memberProfile(userId: string): Typed<"MemberProfile"> | undefined {
    return this.all("MemberProfile").find((p) => p.author === userId);
  }

  /** What to call a member: the name of their profile, or the start of their id until they made one. */
  nameOf(userId: string): string {
    return this.memberProfile(userId)?.body.fields.display_name ?? userId.slice(0, 8);
  }

  /**
   * Whom something can be given to: the members the server listed, or, when
   * it could not be asked, those whose profile the device holds; by name.
   */
  get people(): { id: string; name: string }[] {
    const ids = this.members?.map((m) => m.user_id) ?? this.all("MemberProfile").map((p) => p.author);
    return ids.map((id) => ({ id, name: this.nameOf(id) })).sort((a, b) => a.name.localeCompare(b.name));
  }
}

/** A subgroup as its parent's screens name it. */
export interface Subgroup {
  id: string;
  /** Absent while the device holds no key of it. */
  name: string | undefined;
  /** A side chat of its parent, or a group of its own. */
  chat: boolean;
}

/** What every screen of a group draws from: the group's own profile, and the members' for their names. */
export const ALWAYS: readonly TypeName[] = ["GroupProfile", "MemberProfile"];

function oldestFirst(a: ObjectView, b: ObjectView): number {
  return a.authored_at_ms - b.authored_at_ms || (a.id < b.id ? -1 : 1);
}

/**
 * Reads a group for its screens: the objects from the device's store,
 * which answers offline too, and the group's entry from the server, which
 * may not. When the server cannot be asked the objects still show.
 */
export function useGroup(client: Client, groupId: string, sync: SyncState, needs: readonly TypeName[]): { read: Read<GroupData>; write: Write } {
  // Only the types the shown screen draws are asked for and opened (`listObjectsOf`).
  const types = [...ALWAYS, ...needs.filter((t) => !ALWAYS.includes(t))];
  const read = useRead(
    sync,
    async () => {
      const objects = (await client.core.listObjectsOf(groupId, types)).sort(oldestFirst);
      let group: GroupView | undefined;
      let members: Membership[] | undefined;
      let unreachable: string | undefined;
      let subgroups: Subgroup[] = [];
      let fresh = true;
      try {
        // The server's answer, or what the device last heard when it gives none: the role is known without a network.
        const known = await client.core.knownGroups();
        const groups = known.groups;
        fresh = known.fresh;
        group = groups.find((g) => g.id === groupId);
        if (group) {
          const listed = await client.core.knownMembers(groupId).catch((e: unknown) => {
            if (isClientClosed(e)) throw e;
            return undefined;
          });
          members = listed?.members;
          fresh = fresh && listed?.fresh !== false;
        }
        subgroups = await Promise.all(
          groups
            .filter((g) => g.parent_group_id === groupId)
            .map(async (g) => {
              const profile = g.holds_keys ? await client.core.readObject(g.id, client.core.groupProfileId(g.id)) : undefined;
              const fields = profile && isType(profile, "GroupProfile") ? profile.body.fields : undefined;
              return { id: g.id, name: fields?.name, chat: fields?.kind === "Chat" };
            }),
        );
      } catch (e) {
        if (isClientClosed(e)) throw e;
        unreachable = describeError(e);
      }
      return new GroupData(group, members, unreachable, fresh && unreachable === undefined, objects, client.core.groupProfileId(groupId), client.core.generalPoolId(groupId), subgroups, types);
    },
    [client, groupId, types.join()],
  );
  const write = useWrite(sync, read.reload);
  return { read, write };
}

/** What every screen of a group is given. */
export interface SectionProps {
  client: Client;
  groupId: string;
  /** The signed-in user. */
  userId: string;
  data: GroupData;
  write: Write;
  sync: SyncState;
  /**
   * The person reads this group only (a viewer): no form and no edit or
   * delete is shown. The core's refusal is the backstop, not the screen
   * (docs/01-deappje/07-shells.md, "What every shell writes the same").
   */
  reads: boolean;
  /** The group's own path, `/g/<id>`. */
  base: string;
  /** What follows the section in the path: an album, a list, a note, a pool. */
  rest: string[];
}
