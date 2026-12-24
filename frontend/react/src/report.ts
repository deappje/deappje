import type { Client, GoneGroup, ObjectBody, SyncFailure, SyncReport } from "./core";
import { isClientClosed } from "./core";
import { keptFile } from "./media/kept";

// What a sync's report asks of a shell (core/AGENTS.md, "Wake-ups"): what
// the sync could not do alone it says, and the shell acts on it after
// every sync. Some of it is told to the person, in words; a file a holder
// is asked for is supplied where this browser still has its bytes.

/** Something a sync did that the person should know. */
export interface Notice {
  id: string;
  text: string;
  /** A group that is not the person's any more: what the browser holds of it can be exported, or forgotten. */
  gone?: GoneGroup;
}

/** The words a person wrote in a value: its text, its title, its name. */
export function wordsOf(body: ObjectBody | undefined): string {
  const fields = (body?.fields ?? {}) as Record<string, unknown>;
  for (const field of ["text", "title", "name", "question", "description", "display_name", "caption"]) {
    const value = fields[field];
    if (typeof value === "string" && value.trim()) return value.trim();
  }
  return "";
}

const WRITES = { create: "What you wrote", edit: "Your change", delete: "Your delete" } as const;

/** What a report has to tell, in words; `nameOf` is what a group is called here. */
export function tell(report: SyncReport, nameOf: (groupId: string) => string, stamp: number): Notice[] {
  const notices: Notice[] = [];
  const add = (key: string, text: string, gone?: GoneGroup) => notices.push({ id: `${stamp}/${key}`, text, gone });
  for (const g of report.groups_gone) {
    add(`gone/${g.group_id}`, `${g.deleted ? `${nameOf(g.group_id)} was deleted by an admin.` : `You are no longer in ${nameOf(g.group_id)}.`} What this browser holds of it is still here until you forget it.`, g);
  }
  for (const r of report.retention_swept) {
    add(`swept/${r.group_id}`, `${r.messages === 1 ? "A chat message" : `${r.messages} chat messages`} in ${nameOf(r.group_id)} had been there longer than the group keeps them, and ${r.messages === 1 ? "was" : "were"} deleted.`);
  }
  for (const w of report.writes_refused) {
    // A note's writing is bytes in its body: the core gives the note's text with it.
    const words = w.text?.trim() || wordsOf(w.body);
    // The write left the outbox and what the browser holds is what the server has: the words are kept here to be written again.
    add(`refused/${w.object_id}/${w.write}`, `${WRITES[w.write]} in ${nameOf(w.group_id)} was not accepted (${w.reason})${w.write === "delete" ? ": it is back." : words ? `, and is not there any more: “${words}”` : "."}`);
  }
  for (const d of report.edits_dropped) add(`dropped/${d.object_id}`, `A change of yours in ${nameOf(d.group_id)} was dropped: what it changed was deleted meanwhile.`);
  for (const i of report.invalid) add(`invalid/${i.object_id}`, `A change of yours in ${nameOf(i.group_id)} does not fit with someone else's (${i.reason}). It is kept here and not sent: change it, and it goes.`);
  for (const p of report.pin_alerts) add(`pin/${p.device_id}`, `A device (${p.device_id}) now shows another key, ${p.offered}, than the one this browser knows it by, ${p.pinned}. Nothing is taken from it until its owner has confirmed the change.`);
  return notices;
}

/** Whether a sync could not reach the server for some part: that is being offline, not a failure, and the next sync tries again. */
export function unreachable(report: SyncReport): boolean {
  return report.failures.some((f) => f.kind === "unreachable");
}

/**
 * What a sync could not do, in words, one sentence a failure; nothing for
 * the parts the server could not be reached for, which the screen shows
 * as being offline. `nameOf` is what a group is called here.
 */
export function failureWords(report: SyncReport, nameOf: (groupId: string) => string): string | undefined {
  const words = report.failures.flatMap((f) => (f.kind === "unreachable" ? [] : [failureWord(f, nameOf)]));
  return words.length > 0 ? [...new Set(words)].join(" ") : undefined;
}

/** One failure in words: what happened, and what comes of it. */
function failureWord(f: SyncFailure, nameOf: (groupId: string) => string): string {
  const of = f.group_id ? ` ${nameOf(f.group_id)}` : "";
  const detail = f.detail ? ` (${f.detail})` : "";
  switch (f.kind) {
    case "unreachable":
      return `The server could not be reached for${of || " the sync"}; the next sync tries again.`;
    case "server_failed":
      return `The server failed while syncing${of}; the next sync tries again.`;
    case "refused":
      if (f.code === "permission_denied") return `The server did not let this browser sync${of}: you may no longer be in it, or you were signed out.`;
      if (f.code === "not_found") return `The server does not know${of || " what this browser asked for"} any more.`;
      return `The server refused part of the sync${of ? ` of${of}` : ""}${detail}.`;
    case "no_key":
      return `This browser holds no key of${of || " a group"} yet; a device that holds one approves it.`;
    case "other":
      return `Part of the sync${of ? ` of${of}` : ""} did not go${detail}.`;
  }
}

/** A group's name as this browser can read it, for a notice. */
export async function groupNames(client: Client, report: SyncReport): Promise<Map<string, string>> {
  const failed = report.failures.flatMap((f) => (f.group_id ? [{ group_id: f.group_id }] : []));
  const ids = new Set([...report.groups_gone, ...report.retention_swept, ...report.writes_refused, ...report.edits_dropped, ...report.invalid, ...failed].map((x) => x.group_id));
  const names = new Map<string, string>();
  await Promise.all(
    [...ids].map(async (id) => {
      const profile = await client.core.readObject(id, client.core.groupProfileId(id)).catch(() => undefined);
      if (profile?.body.type === "GroupProfile") names.set(id, profile.body.fields.name);
    }),
  );
  return names;
}

/**
 * A file the bucket let go, asked for by someone: where this browser
 * still holds its bytes, it puts them back. A file it does not hold, or a
 * supply that fails, is another holder's to answer.
 */
export async function supplyWanted(client: Client, report: SyncReport): Promise<void> {
  for (const wanted of report.files_wanted) {
    const bytes = keptFile(client.core, wanted.group_id, wanted.object_id, wanted.file);
    if (!bytes) continue;
    try {
      await client.core.supplyFile(wanted.group_id, wanted.object_id, bytes);
    } catch (e) {
      if (isClientClosed(e)) return;
    }
  }
}
