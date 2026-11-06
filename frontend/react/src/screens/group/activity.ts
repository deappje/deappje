import type { ObjectView, TimelineEntry } from "../../core";
import { isType } from "../../core/objects";
import { formatAmount } from "./amounts";
import { minuteValue } from "./dates";

// The timeline's activity as a person reads it. What happened, who did it,
// how often and to what is the core's entry (`timeline()`); here it is put
// into words and given the place it leads to. Nothing is counted or folded.

/** One or several of something: "a photo", "12 photos". */
function some(n: number, one: string, many: string): string {
  return n === 1 ? one : `${n} ${many}`;
}

/** What to call the thing an entry is about when it has no title of its own. */
function thing(type: string): string {
  switch (type) {
    case "Photo":
      return "a photo";
    case "Message":
      return "a message";
    case "Venue":
      return "a place";
    case "Event":
      return "an event";
    case "Poll":
      return "a poll";
    case "Expense":
      return "an expense";
    case "TodoItem":
      return "an item";
    case "Note":
      return "a note";
    case "Album":
      return "an album";
    default:
      return "something";
  }
}

/** The title an object goes by, where it has one. */
function titleOf(o: ObjectView | undefined): string {
  if (!o) return "";
  if (isType(o, "Album") || isType(o, "TodoList") || isType(o, "Note") || isType(o, "ExpensePool") || isType(o, "Event")) return o.body.fields.title;
  if (isType(o, "Poll")) return o.body.fields.question;
  if (isType(o, "Venue")) return o.body.fields.name;
  return "";
}

/**
 * An entry of the timeline that is no post, in words: "Anna added 12
 * photos to Summer". `who` is the actor's name; `find` looks an object up
 * among what the device holds of the entry's group.
 */
export function sentence(entry: TimelineEntry, who: string, find: (id: string | undefined) => ObjectView | undefined): string {
  const n = entry.count;
  const about = entry.subject_title || thing(entry.subject_type);
  // What was made, by its title when one thing was; how many otherwise.
  const made = (named: string, unnamed: string, many: string) => {
    const title = titleOf(find(entry.object_ids[0]));
    return n === 1 ? (title ? `${named} ${title}` : unnamed) : `${n} ${many}`;
  };
  switch (entry.kind) {
    case "post":
      return `${who} posted`;
    case "photo_added":
      return `${who} added ${some(n, "a photo", "photos")} to ${entry.subject_title || "an album"}`;
    case "album_created":
      return `${who} made ${made("the album", "an album", "albums")}`;
    case "commented":
      return `${who} ${n === 1 ? "commented" : `wrote ${n} comments`} on ${about}`;
    case "reacted":
      return `${who} reacted to ${about}`;
    case "list_created":
      return `${who} made ${made("the list", "a list", "lists")}`;
    case "todo_added":
      return `${who} added ${some(n, "an item", "items")} to ${entry.subject_title || "a list"}`;
    case "todo_ticked":
      // Who ticked is not in the value: the entry names nobody.
      return `${n === 1 ? "An item was" : `${n} items were`} ticked off on ${entry.subject_title || "a list"}`;
    case "note_created":
      return `${who} made ${made("the note", "a note", "notes")}`;
    case "note_edited":
      return `${who} edited ${entry.subject_title || "a note"}`;
    case "pool_created":
      return `${who} made ${made("the pool", "a pool", "pools")}`;
    case "expense_added": {
      const expense = find(entry.object_ids[0]);
      if (n === 1 && expense && isType(expense, "Expense")) return `${who} added ${formatAmount(expense.body.fields.amount, expense.body.fields.currency)} for ${expense.body.fields.description || "an expense"}`;
      return `${who} added ${some(n, "an expense", "expenses")} to ${entry.subject_title || "a pool"}`;
    }
    case "settled":
      return `${who} wrote down ${some(n, "a settlement", "settlements")} in ${entry.subject_title || "a pool"}`;
    case "event_created": {
      const title = titleOf(find(entry.object_ids[0]));
      return n === 1 ? `${who} planned ${title || "an event"}` : `${who} planned ${n} events`;
    }
    case "poll_started":
      return `${who} started ${made("the poll", "a poll", "polls")}`;
    case "voted":
      return `${who} voted on ${entry.subject_title || "a poll"}`;
    case "message_sent":
      return `${who} sent ${some(n, "a message", "messages")}`;
    case "thread_reply":
      return `${who} replied${n > 1 ? ` ${n} times` : ""} to ${entry.subject_title || "a message"}`;
    case "venue_added":
      return `${who} added ${made("the place", "a place", "places")}`;
  }
}

/** The page of an object within its group: where a comment on it, or a reaction to it, leads. */
function pageOf(o: ObjectView | undefined, find: (id: string | undefined) => ObjectView | undefined): string {
  if (!o) return "";
  switch (o.body.type) {
    case "Album":
      return `/photos/${o.id}`;
    case "Photo": {
      const parent = find(o.parent_id);
      // A photo has a page of its own in an album; under a post or a message it is shown with them.
      return parent && isType(parent, "Album") ? `/photos/${parent.id}/${o.id}` : pageOf(parent, find);
    }
    case "Message":
      return "/chat";
    case "TodoList":
      return `/lists/${o.id}`;
    case "TodoItem":
      return o.parent_id ? `/lists/${o.parent_id}` : "/lists";
    case "Note":
      return `/notes/${o.id}`;
    case "ExpensePool":
      return `/money/${o.id}`;
    case "Expense":
    case "Settlement":
      return o.parent_id ? `/money/${o.parent_id}` : "/money";
    case "Event":
      // The calendar opens at a month: the one the event starts in, here.
      return isType(o, "Event") ? `/calendar/${(o.body.fields.all_day ? new Date(o.body.fields.starts).toISOString() : minuteValue(o.body.fields.starts)).slice(0, 7)}` : "/calendar";
    case "Poll":
      return "/polls";
    case "Venue":
      return "/places";
    default:
      return "";
  }
}

/** Where an entry leads: the path, under its group's own, of what it is about. */
export function leadsTo(entry: TimelineEntry, find: (id: string | undefined) => ObjectView | undefined): string {
  switch (entry.kind) {
    case "post":
      return "";
    case "message_sent":
    case "thread_reply":
      return "/chat";
    case "poll_started":
    case "voted":
      return "/polls";
    case "venue_added":
      return "/places";
    case "photo_added":
    case "todo_added":
    case "todo_ticked":
    case "note_edited":
    case "expense_added":
    case "settled":
    case "commented":
    case "reacted":
      // What the events share: the album, the list, the note, the pool, what was commented on.
      return pageOf(find(entry.subject_id), find) || fallback(entry);
    case "album_created":
    case "list_created":
    case "note_created":
    case "pool_created":
    case "event_created":
      // One thing made leads to it; several lead to where they are listed.
      return (entry.count === 1 && pageOf(find(entry.object_ids[0]), find)) || fallback(entry);
  }
}

/** The section an entry belongs to, when the device does not hold what it is about. */
function fallback(entry: TimelineEntry): string {
  switch (entry.kind) {
    case "photo_added":
    case "album_created":
      return "/photos";
    case "todo_added":
    case "todo_ticked":
    case "list_created":
      return "/lists";
    case "note_created":
    case "note_edited":
      return "/notes";
    case "pool_created":
    case "expense_added":
    case "settled":
      return "/money";
    case "event_created":
      return "/calendar";
    default:
      return "";
  }
}
