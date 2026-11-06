import { type ComponentType, useEffect, useRef } from "react";
import type { Client, GroupSection } from "../../core";
import { useLinkClick } from "../../router";
import type { SyncState } from "../../sync";
import { Unread } from "../Unread";
import { useDerived } from "../use";
import { Calendar } from "./Calendar";
import { Chat } from "./Chat";
import { type SectionProps, useGroup } from "./data";
import { Invite } from "./Invite";
import { Lists } from "./Lists";
import { Members } from "./Members";
import { Money } from "./Money";
import { Notes } from "./Notes";
import { Photos } from "./Photos";
import { Places } from "./Places";
import { Polls } from "./Polls";
import { Settings } from "./Settings";
import { Timeline } from "./Timeline";

interface Page {
  /** The path under the group: empty for the timeline, where a group opens. */
  path: string;
  title: string;
  screen: ComponentType<SectionProps>;
  /** The section as the core counts what is unread in it; a page that is no section has none. */
  section?: GroupSection;
}

/**
 * A group's sections, in the order every shell shows them
 * (docs/01-deappje/07-shells.md, "Screen map"): a side list in the
 * browser, a scrolling bar under the title at a phone's width.
 */
export const SECTIONS: Page[] = [
  { path: "", title: "Timeline", screen: Timeline, section: "timeline" },
  { path: "chat", title: "Chat", screen: Chat, section: "chat" },
  { path: "photos", title: "Photos", screen: Photos, section: "photos" },
  { path: "lists", title: "Lists", screen: Lists, section: "lists" },
  { path: "notes", title: "Notes", screen: Notes, section: "notes" },
  { path: "calendar", title: "Calendar", screen: Calendar, section: "calendar" },
  { path: "polls", title: "Polls", screen: Polls, section: "polls" },
  { path: "money", title: "Money", screen: Money, section: "money" },
  // The ninth section is the Map (round 26); until it has its tiles it is the list of recommendations.
  { path: "places", title: "Map", screen: Places, section: "places" },
];

/** What a group has beside its sections: who is in it, how someone joins, how it is set up. */
export const PAGES: Page[] = [
  { path: "members", title: "Members", screen: Members },
  { path: "invite", title: "Invite", screen: Invite },
  { path: "settings", title: "Settings", screen: Settings },
];

/**
 * A group: its title, its sections and the one the path names. The path
 * is the state, `/g/<id>/<section>/…`, so a reload or a shared link opens
 * the same place.
 */
export function Group({ client, groupId, userId, sync, path }: { client: Client; groupId: string; userId: string; sync: SyncState; path: string[] }) {
  const { read, write } = useGroup(client, groupId, sync);
  const onLink = useLinkClick();
  const base = `/g/${groupId}`;
  const data = read.data;
  const error = write.error ?? read.error;
  // At a phone's width the sections are a bar that scrolls: the open one is brought into it.
  const sections = useRef<HTMLElement>(null);
  const open = path[0] ?? "";
  const shown = data !== undefined;
  useEffect(() => {
    sections.current?.querySelector('[aria-current="page"]')?.scrollIntoView?.({ block: "nearest", inline: "nearest" });
  }, [open, shown]);
  // What is unread, per section, as the core counts it. The section that is shown is seen: it is marked
  // so when it opens and whenever the group was read again while it is open, before the counts are asked.
  const section = [...SECTIONS, ...PAGES].find((s) => s.path === open)?.section;
  const held = data !== undefined && data.group?.holds_keys !== false;
  const unread = useDerived(async () => {
    if (!held) return undefined;
    if (section) await client.core.markSeen(groupId, section);
    return new Map((await client.core.unread(groupId)).sections.map((s) => [s.section, s.count]));
  }, [client, groupId, data, section, held]);

  if (!data) {
    return (
      <>
        <h1>Group</h1>
        {error ? <p className="notice-error">{error}</p> : <p className="notice">Loading…</p>}
      </>
    );
  }
  if (data.group && !data.group.holds_keys) {
    return (
      <>
        <h1>Waiting for approval</h1>
        <p>This browser holds no key of this group yet. A member who does sees its request on their Approvals page; the invite link vouches for it, or they compare this browser's fingerprint.</p>
        {error && <p className="notice-error">{error}</p>}
      </>
    );
  }
  if (!data.group && !data.unreachable && data.objects.length === 0) {
    return (
      <>
        <h1>Group</h1>
        <p className="notice">
          You are not in this group.{" "}
          <a href="/" onClick={onLink}>
            Back to your groups
          </a>
        </p>
      </>
    );
  }

  const page = [...SECTIONS, ...PAGES].find((s) => s.path === (path[0] ?? ""));
  // A group the server no longer lists for the person is gone (deleted, left elsewhere, removed from):
  // what the browser holds of it is still read, and nothing is written to it.
  const gone = data.group === undefined && !data.unreachable;
  const reads = gone || data.group?.role === "viewer";
  const Section = page?.screen;
  const href = (p: Page) => (p.path ? `${base}/${p.path}` : base);

  return (
    <div className="group">
      <header className="group-head">
        <h1>{data.profile?.name ?? "Unnamed group"}</h1>
        <nav aria-label="Group">
          {PAGES.map((p) => (
            <a key={p.path} href={href(p)} onClick={onLink} aria-current={p === page ? "page" : undefined}>
              {p.title}
            </a>
          ))}
        </nav>
      </header>
      <nav className="sections" aria-label="Sections" ref={sections}>
        {SECTIONS.map((s) => (
          <a key={s.path} href={href(s)} onClick={onLink} aria-current={s === page ? "page" : undefined}>
            {s.title}
            {s !== page && s.section && <Unread count={unread.value?.get(s.section)} />}
          </a>
        ))}
      </nav>
      <section className="section" aria-labelledby="section-title">
        {error && <p className="notice-error">{error}</p>}
        {data.unreachable && !error && <p className="notice">The server could not be asked ({data.unreachable}); this is what the browser holds.</p>}
        {gone ? <p className="notice">This group is not yours any more. What this browser holds of it is shown here until you forget it; its settings export it.</p> : reads && <p className="notice">You read this group only.</p>}
        {page && Section ? (
          <>
            <h2 id="section-title">{page.title}</h2>
            <Section client={client} groupId={groupId} userId={userId} data={data} write={write} sync={sync} reads={reads} base={base} rest={path.slice(1)} />
          </>
        ) : (
          <>
            <h2 id="section-title">Not found</h2>
            <p className="notice">This group has no such page.</p>
          </>
        )}
      </section>
    </div>
  );
}
