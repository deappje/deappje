import { type FormEvent, useState } from "react";
import { body, type Fields, type Typed } from "../../core/objects";
import type { SectionProps } from "./data";
import { DAY, dayOf, dayTitle, dayValue, minuteOf, minuteValue } from "./dates";

// An event's times are milliseconds. A timed event is its two instants,
// entered and shown in this browser's time zone. An all-day event is its
// days, whoever looks at it: `starts` is the midnight UTC of its first day
// and `ends` the midnight UTC of the day after its last, so one day has
// `ends` a day after `starts`, as a calendar file counts
// (docs/01-deappje/07-shells.md, "What every shell writes the same"; the
// core's calendar reads that form).

/** The day an event is listed under, `YYYY-MM-DD`. */
function dayKey(event: Fields["Event"]): string {
  return event.all_day ? dayValue(event.starts) : minuteValue(event.starts).slice(0, 10);
}

function clock(ms: number): string {
  return new Date(ms).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
}

/** When an event is, beyond the day it is listed under. */
function span(event: Fields["Event"]): string {
  if (event.all_day) {
    const last = dayValue(Math.max(event.starts, event.ends - DAY));
    return last === dayValue(event.starts) ? "All day" : `All day, until ${dayTitle(last)}`;
  }
  if (event.ends === event.starts) return clock(event.starts);
  const sameDay = minuteValue(event.starts).slice(0, 10) === minuteValue(event.ends).slice(0, 10);
  return `${clock(event.starts)} to ${sameDay ? clock(event.ends) : `${dayTitle(minuteValue(event.ends).slice(0, 10))}, ${clock(event.ends)}`}`;
}

/**
 * A group's calendar: its events by date, created and edited in one form
 * that refuses an end before its start before anything is written. The
 * members' birthdays and a yearly event's coming occurrences are the
 * core's derivation and join the list when the core has it; until then a
 * yearly event stands at the date it was given.
 */
export function Calendar(ctx: SectionProps) {
  const { client, groupId, data, write, reads } = ctx;
  const events = data.all("Event").sort((a, b) => a.body.fields.starts - b.body.fields.starts || (a.id < b.id ? -1 : 1));
  const [editing, setEditing] = useState<string | undefined>();
  const days = new Map<string, Typed<"Event">[]>();
  for (const e of events) {
    const key = dayKey(e.body.fields);
    days.set(key, [...(days.get(key) ?? []), e]);
  }
  const edited = data.one(editing, "Event");

  return (
    <>
      {events.length === 0 ? (
        <p className="notice">Nothing planned yet.</p>
      ) : (
        [...days].map(([key, onDay]) => (
          <section key={key} className="day" aria-labelledby={`day-${key}`}>
            <h3 id={`day-${key}`}>
              <time dateTime={key}>{dayTitle(key)}</time>
            </h3>
            <ul className="list">
              {onDay.map((e) => (
                <li key={e.id} className={e.pending ? "pending" : ""}>
                  <div>
                    <strong>{e.body.fields.title}</strong>
                    <p className="meta">
                      {span(e.body.fields)}
                      {e.body.fields.location && ` · ${e.body.fields.location}`}
                      {e.body.fields.yearly && " · every year"}
                    </p>
                  </div>
                  {!reads && (
                    <span className="actions">
                      <button type="button" className="link" onClick={() => setEditing(e.id)} aria-label={`Edit ${e.body.fields.title}`} disabled={write.busy}>
                        Edit
                      </button>
                      <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, e.id))} aria-label={`Delete ${e.body.fields.title}`} disabled={write.busy}>
                        Delete
                      </button>
                    </span>
                  )}
                </li>
              ))}
            </ul>
          </section>
        ))
      )}
      {/* Keyed by what it edits: another event, or none, is another form. */}
      {!reads && <EventForm key={edited?.id ?? "new"} ctx={ctx} event={edited} onDone={() => setEditing(undefined)} />}
    </>
  );
}

function EventForm({ ctx, event, onDone }: { ctx: SectionProps; event: Typed<"Event"> | undefined; onDone: () => void }) {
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
