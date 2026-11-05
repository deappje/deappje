import { type FormEvent, useState } from "react";
import { type Answer, body, type Fields, type PollKind, type PollOption, type Typed } from "../../core/objects";
import type { SectionProps } from "./data";
import { Byline } from "./parts";

function moment(ms: number): string {
  return new Date(ms).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
}

const ANSWERS: { answer: Answer; label: string }[] = [
  { answer: "Yes", label: "Yes" },
  { answer: "Maybe", label: "Maybe" },
  { answer: "No", label: "No" },
];

/**
 * A group's polls, newest first: a choice among options, or dates with a
 * yes, maybe or no on each. One's own vote is shown and changed in place:
 * it is one object per person per poll, so voting again edits it. How the
 * votes add up is the core's tally and is shown when the core has it; no
 * one else's vote is drawn here.
 */
export function Polls(ctx: SectionProps) {
  const polls = ctx.data.all("Poll").reverse();
  return (
    <>
      {polls.length === 0 ? (
        <p className="notice">No polls yet.</p>
      ) : (
        <ul className="posts">
          {polls.map((p) => (
            <li key={p.id} className={p.pending ? "pending" : ""}>
              <Poll ctx={ctx} poll={p} />
            </li>
          ))}
        </ul>
      )}
      {!ctx.reads && <PollForm {...ctx} />}
    </>
  );
}

function Poll({ ctx, poll }: { ctx: SectionProps; poll: Typed<"Poll"> }) {
  const { client, groupId, userId, data, write, reads } = ctx;
  const { question, kind, multi, closes_at } = poll.body.fields;
  const options = [...poll.body.fields.options].sort((a, b) => a.pos - b.pos);
  const vote = data.children(poll.id, "Vote").find((v) => v.author === userId);
  const mine = new Map(vote?.body.fields.answers.map((a) => [a.option_id, a.answer]));
  const closed = closes_at !== undefined && closes_at <= Date.now();
  const off = write.busy || closed || reads;

  /** The vote as it stands with one option's answer set, or taken out. */
  const cast = (answers: Fields["Vote"]["answers"]) => void write.run(() => client.core.createObject(groupId, poll.id, body("Vote", { answers })));
  const answer = (option: PollOption, given: Answer | undefined) => {
    if (kind === "Choice" && !multi) return cast(given ? [{ option_id: option.id, answer: given }] : []);
    const rest = options.filter((o) => o.id !== option.id && mine.has(o.id)).map((o) => ({ option_id: o.id, answer: mine.get(o.id)! }));
    cast(given ? [...rest, { option_id: option.id, answer: given }] : rest);
  };
  const chosen = options.filter((o) => mine.get(o.id) === "Yes").map((o) => o.text);

  return (
    <article aria-label={question}>
      <p className="text">
        <strong>{question}</strong>
      </p>
      {reads ? (
        // A viewer reads the poll: its options, and nothing to answer with.
        <ul className="options">
          {options.map((o) => (
            <li key={o.id}>{o.slot === undefined ? o.text : moment(o.slot)}</li>
          ))}
        </ul>
      ) : kind === "Choice" ? (
        <fieldset className="options" disabled={off}>
          <legend className="meta">{multi ? "Choose any" : "Choose one"}</legend>
          {options.map((o) => (
            <label key={o.id} className="check">
              {multi ? (
                <input type="checkbox" checked={mine.get(o.id) === "Yes"} onChange={(e) => answer(o, e.target.checked ? "Yes" : undefined)} />
              ) : (
                <input type="radio" name={`poll-${poll.id}`} checked={mine.get(o.id) === "Yes"} onChange={() => answer(o, "Yes")} />
              )}
              {o.text}
            </label>
          ))}
        </fieldset>
      ) : (
        options.map((o) => (
          <fieldset key={o.id} className="options slot" disabled={off}>
            <legend>{o.slot === undefined ? o.text : moment(o.slot)}</legend>
            {ANSWERS.map(({ answer: a, label }) => (
              <label key={a} className="check">
                <input type="radio" name={`poll-${poll.id}-${o.id}`} checked={mine.get(o.id) === a} onChange={() => answer(o, a)} />
                {label}
              </label>
            ))}
          </fieldset>
        ))
      )}
      <p className="meta" role="status">
        {reads ? "" : !vote ? "You have not answered yet." : kind === "Choice" ? (chosen.length > 0 ? `Your answer: ${chosen.join(", ")}` : "Your answer: none of these") : "Your answers are marked."}
        {vote?.pending && " · sending"}
      </p>
      <Byline of={poll} data={data}>
        {closes_at !== undefined && ` · ${closed ? "closed" : "closes"} ${moment(closes_at)}`}
        {vote && !closed && !reads && (
          <>
            {" · "}
            <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, vote.id))} disabled={write.busy}>
              Take my answer back
            </button>
          </>
        )}
        {poll.author === userId && !reads && (
          <>
            {" · "}
            <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, poll.id))} disabled={write.busy}>
              Delete
            </button>
          </>
        )}
      </Byline>
    </article>
  );
}

function PollForm({ client, groupId, write }: SectionProps) {
  const [question, setQuestion] = useState("");
  const [kind, setKind] = useState<PollKind>("Choice");
  const [entries, setEntries] = useState(["", ""]);
  const [multi, setMulti] = useState(false);
  const [closes, setCloses] = useState("");
  const [problem, setProblem] = useState<string | undefined>();
  const dates = kind === "Dates";

  const start = async (e: FormEvent) => {
    e.preventDefault();
    const filled = entries.map((v) => v.trim()).filter(Boolean);
    if (!question.trim()) return setProblem("The poll needs a question.");
    if (filled.length === 0) return setProblem(dates ? "The poll needs a date." : "The poll needs an option.");
    setProblem(undefined);
    // An option's id is part of the poll's value: a vote names it.
    const options: PollOption[] = filled.map((v, i) => (dates ? { id: crypto.randomUUID(), text: "", slot: new Date(v).getTime(), pos: i + 1 } : { id: crypto.randomUUID(), text: v, pos: i + 1 }));
    const closesAt = closes ? new Date(closes).getTime() : undefined;
    const poll = body("Poll", { question: question.trim(), kind, options, multi: dates || multi, closes_at: closesAt });
    if (await write.run(() => client.core.createObject(groupId, undefined, poll))) {
      setQuestion("");
      setEntries(["", ""]);
      setMulti(false);
      setCloses("");
    }
  };

  return (
    <form className="fields" onSubmit={start} aria-label="A new poll">
      <h3>A new poll</h3>
      <label>
        Question
        <input value={question} onChange={(e) => setQuestion(e.target.value)} disabled={write.busy} />
      </label>
      <label>
        Kind
        <select
          value={kind}
          onChange={(e) => {
            setKind(e.target.value as PollKind);
            setEntries(["", ""]);
          }}
          disabled={write.busy}
        >
          <option value="Choice">A choice</option>
          <option value="Dates">Dates</option>
        </select>
      </label>
      {entries.map((value, i) => (
        <label key={i}>
          {dates ? `Date ${i + 1}` : `Option ${i + 1}`}
          <input type={dates ? "datetime-local" : "text"} value={value} onChange={(e) => setEntries(entries.map((v, j) => (j === i ? e.target.value : v)))} disabled={write.busy} />
        </label>
      ))}
      <span className="actions">
        <button type="button" className="link" onClick={() => setEntries([...entries, ""])} disabled={write.busy}>
          {dates ? "Another date" : "Another option"}
        </button>
      </span>
      {!dates && (
        <label className="check">
          <input type="checkbox" checked={multi} onChange={(e) => setMulti(e.target.checked)} disabled={write.busy} />
          Several answers allowed
        </label>
      )}
      <label>
        Closes (optional)
        <input type="datetime-local" value={closes} onChange={(e) => setCloses(e.target.value)} disabled={write.busy} />
      </label>
      {problem && (
        <p className="notice-error" role="alert">
          {problem}
        </p>
      )}
      <span className="actions">
        <button type="submit" disabled={write.busy}>
          Start the poll
        </button>
      </span>
    </form>
  );
}
