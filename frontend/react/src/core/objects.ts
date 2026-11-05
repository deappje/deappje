import type { FileRef, ObjectBody, ObjectView } from "../wasm/deappje_core.js";

// The fields of every object type as the core hands them over, in the
// core's names (core/src/types.rs, docs/01-deappje/06-object-types.md):
// ids as text, times as milliseconds, byte fields as number arrays, enums
// as their variant names. The core's own declaration types four of them
// and leaves the rest open; this is the same shape, typed for the screens.
// Nothing here reads a value: the core decoded it.

export type { FileRef };

export interface Geo {
  lat: number;
  lng: number;
}

export interface Birthday {
  month: number;
  day: number;
  year?: number;
}

export interface Participant {
  user_id: string;
  /** The weight, or the exact amount in minor units; 0 in an equal split. */
  share: number;
}

export interface PollOption {
  id: string;
  text: string;
  /** The slot of a dates poll, milliseconds. */
  slot?: number;
  pos: number;
}

export type Answer = "No" | "Yes" | "Maybe";
export type GroupKind = "Group" | "Chat";
export type Split = "Equal" | "Weights" | "Exact";
export type ExpenseKind = "Expense" | "Ticket";
export type ShareStatus = "Held" | "Offered" | "Used";
export type PollKind = "Choice" | "Dates";
export type VenueCategory = "Other" | "Bar" | "Pub" | "Club" | "Restaurant";

export interface Fields {
  GroupProfile: { name: string; description: string; avatar: number[]; message_retention_months?: number; kind: GroupKind };
  MemberProfile: { display_name: string; avatar: number[]; birthday?: Birthday };
  InviteSecret: { invite_id: string; secret: number[] };
  Post: { text: string };
  Photo: { width: number; height: number; taken_at?: number; caption: string; thumbnail: number[]; full?: FileRef };
  Album: { title: string; cover_photo_id?: string };
  Comment: { text: string };
  Reaction: { emoji: string };
  TodoList: { title: string };
  TodoItem: { text: string; done: boolean; assignee?: string; due?: number; pos: number };
  Note: { title: string };
  NoteUpdate: { update: number[]; seq_hint: number };
  Expense: { amount: number; currency: string; paid_by: string; participants: Participant[]; split: Split; kind: ExpenseKind; description: string; date: number };
  Settlement: { from: string; to: string; amount: number; currency: string; date: number };
  TicketShare: { holder_user_id?: string; holder_name: string; status: ShareStatus; file?: FileRef };
  ExpensePool: { title: string; archived: boolean };
  Event: { title: string; starts: number; ends: number; all_day: boolean; location: string; geo?: Geo; yearly: boolean };
  Poll: { question: string; kind: PollKind; options: PollOption[]; multi: boolean; closes_at?: number };
  Vote: { answers: { option_id: string; answer: Answer }[] };
  Message: { text: string; reply_to?: string };
  Venue: { name: string; category: VenueCategory; address: string; geo?: Geo; url: string; notes: string };
}

export type TypeName = keyof Fields;

/** An object of a known type, its fields typed. */
export type Typed<T extends TypeName> = Omit<ObjectView, "body"> & { body: { type: T; fields: Fields[T] } };

export function isType<T extends TypeName>(o: ObjectView, type: T): o is ObjectView & Typed<T> {
  return o.body.type === type;
}

/** A body to hand to `createObject` or `editObject`. */
export function body<T extends TypeName>(type: T, fields: Fields[T]): ObjectBody {
  return { type, fields } as ObjectBody;
}
