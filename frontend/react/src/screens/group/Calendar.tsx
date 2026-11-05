import { type FormEvent, useState } from "react";
import { type CalendarEntry, describeError, isClientClosed } from "../../core";
import { body, type Fields, type Typed } from "../../core/objects";
import { useDownload } from "../../media/platform";
import { navigate, useLinkClick } from "../../router";
import { useDerived } from "../use";
import type { SectionProps } from "./data";
import { DAY, dayOf, dayTitle, dayValue, minuteOf, minuteValue, monthOf } from "./dates";
import { entryTitle, ics } from "./ics";

// An event's times are milliseconds. A timed event is its two instants,
// entered and shown in this browser's time zone. An all-day event is its
// days, whoever looks at it: `starts` is the midnight UTC of its first day
// and `ends` the midnight UTC of the day after its last, so one day has
// `ends` a day after `starts`, as a calendar file counts
// (docs/01-deappje/07-shells.md, "What every shell writes the same"; the
// core's calendar reads that form).

function clock(ms: number): string {
  return new Date(ms).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
}

/** The day an entry is listed under here: an all-day entry's own first day, a timed one's day in this time zone. */
function dayKey(entry: CalendarEntry): string {
  return entry.all_day ? entry.first_day : minuteValue(entry.starts_ms).slice(0, 10);
}

/** When an entry is, beyond the day it is listed under. */
function span(entry: CalendarEntry): string {
  if (entry.all_day) return entry.last_day === entry.first_day ? "All day" : `All day, until ${dayTitle(entry.last_day)}`;
  if (entry.ends_ms === entry.starts_ms) return clock(entry.starts_ms);
  const sameDay = minuteValue(entry.starts_ms).slice(0, 10) === minuteValue(entry.ends_ms).slice(0, 10);
  return `${clock(entry.starts_ms)} to ${sameDay ? clock(entry.ends_ms) : `${dayTitle(minuteValue(entry.ends_ms).slice(0, 10))}, ${clock(entry.ends_ms)}`}`;
}

/** What a yearly entry's count of years says: the age a birthday brings, how long ago an event was first. */
function years(entry: CalendarEntry): string {
  if (entry.years === undefined) return "";
  if (entry.kind === "birthday") return ` · turns ${entry.years}`;
  return entry.years === 0 ? "" : ` · ${entry.years === 1 ? "a year" : `${entry.years} years`} on`;
}

/**
 * A group's calendar, a month at a time, as the core derives it
 * (`calendar()`): its events, each occurrence of a yearly one, and its
 * members' birthdays, by date. The month is in the path. One form creates
 * and edits an event and refuses an end before its start before anything
 * is written; a birthday is its member's profile and is changed there.
 * "Export .ics" hands the entries shown to the person's own calendar, the
 * browser's half of what a phone does by mirroring.
 */
export function Calendar(ctx: SectionProps) {
  const { client, groupId, data, write, reads, base, rest } = ctx;
  const onLink = useLinkClick();
  const download = useDownload();
  const shown = monthOf(rest[0]);
  const [editing, setEditing] = useState<string | undefined>();
  const [problem, setProblem] = useState<string | undefined>();
  const calendar = useDerived(() => client.core.calendar(groupId, shown.firstDay, shown.lastDay, shown.fromMs, shown.toMs), [client, groupId, data, shown.month]);
  const entries = calendar.value ?? [];
  // By the day each falls on here; an entry that began before the month stands on its first day.
  const days = new Map<string, CalendarEntry[]>();
  for (const entry of entries) {
    const key = dayKey(entry) < shown.firstDay ? shown.firstDay : dayKey(entry);
    days.set(key, [...(days.get(key) ?? []), entry]);
  }
  const edited = data.one(editing, "Event");
  const name = data.profile?.name ?? "deappje";

  /** The entries of a range as a calendar file: what the core answers for it, nothing else. */
  const exportIcs = async (months: number) => {
    const last = monthOf(months === 1 ? shown.month : monthAfter(shown.month, months - 1));
    try {
      const found = months === 1 ? entries : await client.core.calendar(groupId, shown.firstDay, last.lastDay, shown.fromMs, last.toMs);
      download({ name: `${name} ${shown.month}${months === 1 ? "" : ` to ${last.month}`}.ics`, type: "text/calendar", content: ics(found, name, Date.now()) });
      setProblem(undefined);
    } catch (e) {
      if (!isClientClosed(e)) setProblem(describeError(e));
    }
  };

  return (
    <>
      <nav className="month" aria-label="Month">
        <a href={`${base}/calendar/${shown.before}`} onClick={onLink}>
          Earlier
        </a>
        <h3>{shown.title}</h3>
        <a href={`${base}/calendar/${shown.after}`} onClick={onLink}>
          Later
        </a>
      </nav>
      {(problem ?? calendar.error) && <p className="notice-error">{problem ?? calendar.error}</p>}
      {calendar.value === undefined ? (
        <p className="notice">Loading…</p>
      ) : entries.length === 0 ? (
        <p className="notice">Nothing planned this month.</p>
      ) : (
        [...days].sort(([a], [b]) => (a < b ? -1 : 1)).map(([key, onDay]) => (
          <section key={key} className="day" aria-labelledby={`day-${key}`}>
            <h4 id={`day-${key}`}>
              <time dateTime={key}>{dayTitle(key)}</time>
            </h4>
            <ul className="list">
              {onDay.map((entry) => {
                const title = entryTitle(entry);
                // A write of this device that is not sent yet shows as one.
                const pending = data.get(entry.object_id)?.pending;
                return (
                  <li key={entry.key} className={pending ? "pending" : ""} data-key={entry.key} data-kind={entry.kind}>
                    <div>
                      <strong>{title}</strong>
                      <p className="meta">
                        {span(entry)}
                        {entry.location && ` · ${entry.location}`}
                        {entry.kind === "event" && entry.yearly && " · every year"}
                        {years(entry)}
                      </p>
                    </div>
                    {/* An occurrence of a yearly event is the event: changing one changes them all. A birthday is its member's profile. */}
                    {!reads && entry.kind === "event" && (
                      <span className="actions">
                        <button type="button" className="link" onClick={() => setEditing(entry.object_id)} aria-label={`Edit ${title}`} disabled={write.busy}>
                          Edit
                        </button>
                        <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, entry.object_id))} aria-label={`Delete ${title}`} disabled={write.busy}>
                          Delete
                        </button>
                      </span>
                    )}
                  </li>
                );
              })}
            </ul>
          </section>
        ))
      )}
      <p className="actions">
        <button type="button" className="link" onClick={() => void exportIcs(1)} disabled={calendar.value === undefined}>
          Export .ics
        </button>
        <button type="button" className="link" onClick={() => void exportIcs(12)}>
          Export a year from here as .ics
        </button>
      </p>
      {/* Keyed by what it edits: another event, or none, is another form. */}
      {!reads && <EventForm key={edited?.id ?? "new"} ctx={ctx} event={edited} onDone={() => setEditing(undefined)} onSaved={(month) => month !== shown.month && navigate(`${base}/calendar/${month}`)} />}
    </>
  );
}

/** The month `months` after one, as the path names it. */
function monthAfter(month: string, months: number): string {
  const [year, number] = month.split("-").map(Number);
  const then = new Date(year, number - 1 + months, 1);
  return `${then.getFullYear()}-${String(then.getMonth() + 1).padStart(2, "0")}`;
}

function EventForm({ ctx, event, onDone, onSaved }: { ctx: SectionProps; event: Typed<"Event"> | undefined; onDone: () => void; onSaved: (month: string) => void }) {
  const { client, groupId, write } = ctx;
  const was = event?.body.fields;
  const [title, setTitle] = useState(was?.title ?? "");
  const [allDay, setAllDay] = useState(was?.all_day ?? false);
  const [starts, setStarts] = useState(was ? (was.all_day ? dayValue(was.starts) : minuteValue(was.starts)) : "");
  const [ends, setEnds] = useState(was ? (was.all_day ? dayValue(Math.max(was.starts, was.ends - DAY)) : minuteValue(was.ends)) : "");
  const [location, setLocation] = useState(was?.location ?? "");
  const [yearly, setYearly] = useState(was?.yearly ?? false);
  const [problem, setProblem] = useState<string | undefined>();

  const toggleAllDay = (on: boolean) => {
    setAllDay(on);
    // The same days in the other kind of field; a day becomes its noon.
    setStarts(starts && (on ? starts.slice(0, 10) : `${starts}T12:00`));
    setEnds(ends && (on ? ends.slice(0, 10) : `${ends}T12:00`));
  };

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const from = allDay ? dayOf(starts) : minuteOf(starts);
    const last = ends ? (allDay ? dayOf(ends) : minuteOf(ends)) : from;
    if (!title.trim()) return setProblem("The event needs a title.");
    if (from === undefined || last === undefined) return setProblem("The event needs a start.");
    // Refused here, before anything is written; the core would refuse it too.
    if (last < from) return setProblem("The event ends before it starts.");
    setProblem(undefined);
    const fields: Fields["Event"] = { ...was, title: title.trim(), starts: from, ends: allDay ? last + DAY : last, all_day: allDay, location: location.trim(), yearly };
    const value = body("Event", fields);
    const saved = await write.run(() => (event ? client.core.editObject(groupId, event.id, value) : client.core.createObject(groupId, undefined, value)));
    if (!saved) return;
    // The calendar shows the month the event is now in.
    onSaved((allDay ? dayValue(from) : minuteValue(from)).slice(0, 7));
    if (event) {
      onDone();
    } else {
      setTitle("");
      setStarts("");
      setEnds("");
      setLocation("");
      setYearly(false);
    }
  };

  return (
    <form className="fields" onSubmit={submit} aria-label={event ? `Edit ${was?.title}` : "A new event"}>
      <h3>{event ? `Edit ${was?.title}` : "A new event"}</h3>
      <label>
        Title
        <input value={title} onChange={(e) => setTitle(e.target.value)} disabled={write.busy} />
      </label>
      <label className="check">
        <input type="checkbox" checked={allDay} onChange={(e) => toggleAllDay(e.target.checked)} disabled={write.busy} />
        All day
      </label>
      <label>
        Starts
        <input type={allDay ? "date" : "datetime-local"} value={starts} onChange={(e) => setStarts(e.target.value)} disabled={write.busy} />
      </label>
      <label>
        Ends
        <input type={allDay ? "date" : "datetime-local"} value={ends} onChange={(e) => setEnds(e.target.value)} aria-invalid={problem === "The event ends before it starts."} disabled={write.busy} />
      </label>
      <label>
        Where
        <input value={location} onChange={(e) => setLocation(e.target.value)} disabled={write.busy} />
      </label>
      <label className="check">
        <input type="checkbox" checked={yearly} onChange={(e) => setYearly(e.target.checked)} disabled={write.busy} />
        Every year
      </label>
      {problem && (
        <p className="notice-error" role="alert">
          {problem}
        </p>
      )}
      <span className="actions">
        <button type="submit" disabled={write.busy}>
          {event ? "Save the event" : "Add the event"}
        </button>
        {event && (
          <button type="button" onClick={onDone}>
            Cancel
          </button>
        )}
      </span>
    </form>
  );
}
