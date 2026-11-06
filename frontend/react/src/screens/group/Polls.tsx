import { type FormEvent, useState } from "react";
import type { OptionTally, PollTally } from "../../core";
import { type Answer, body, type Fields, type PollKind, type PollOption, type Typed } from "../../core/objects";
import { useDerived } from "../use";
import type { SectionProps } from "./data";
import { minuteValue } from "./dates";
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
 * yes, maybe or no on each. One's own vote is changed in place: it is one
 * object per person per poll, so voting again edits it. How the votes add
 * up is the core's tally (`pollTally`): per option who said yes and
 * maybe, one's own answer, the options in the lead, how many answered and
 * whether the poll has closed by this device's clock.
 */
export function Polls(ctx: SectionProps) {
  const { client, groupId, data } = ctx;
  const polls = data.all("Poll").reverse();
  const tallies = useDerived(async () => new Map(await Promise.all(polls.map(async (p) => [p.id, await client.core.pollTally(groupId, p.id)] as const))), [client, groupId, data]);
  return (
    <>
      {polls.length === 0 ? (
        <p className="notice">No polls yet.</p>
      ) : (
        <ul className="posts">
          {polls.map((p) => (
            <li key={p.id} className={p.pending ? "pending" : ""}>
              <Poll ctx={ctx} poll={p} tally={tallies.value?.get(p.id)} />
            </li>
          ))}
        </ul>
      )}
      {!ctx.reads && <PollForm {...ctx} />}
    </>
  );
}

/** How an option stands, in the tally's own numbers: who said yes, who maybe, how many no. */
function standing(option: OptionTally, dates: boolean, nameOf: (id: string) => string): string {
  const named = (count: number, word: string, who: string[]) => `${count} ${word}${who.length > 0 ? ` (${who.map(nameOf).join(", ")})` : ""}`;
  const parts = [named(option.yes, "yes", option.yes_voters)];
  if (dates || option.maybe > 0) parts.push(named(option.maybe, "maybe", option.maybe_voters));
  if (dates) parts.push(`${option.no} no`);
  return parts.join(" · ");
}

function Poll({ ctx, poll, tally }: { ctx: SectionProps; poll: Typed<"Poll">; tally: PollTally | undefined }) {
  const { client, groupId, userId, data, write, reads } = ctx;
  const { question, kind, multi, closes_at } = poll.body.fields;
  const vote = data.children(poll.id, "Vote").find((v) => v.author === userId);
  const written = new Map(vote?.body.fields.answers.map((a) => [a.option_id, a.answer]));
  // The options in the tally's order, with its counts; until it has answered, as the poll holds them, in `pos` order.
  const options: (Pick<OptionTally, "option_id" | "text" | "slot"> & { tally?: OptionTally })[] = tally
    ? tally.options.map((o) => ({ ...o, tally: o }))
    : [...poll.body.fields.options].sort((x, y) => x.pos - y.pos).map((o) => ({ option_id: o.id, text: o.text, slot: o.slot }));
  // One's own answer is the tally's `mine`; before the tally, what the vote holds.
  const mine = (o: (typeof options)[number]) => (tally ? o.tally?.mine : written.get(o.option_id));
  const voted = tally ? tally.voted : vote !== undefined;
  // Past `closes_at` a poll takes no more answers in the screen: the core says when that is, by this device's clock.
  const closed = tally?.closed ?? false;
  const off = write.busy || closed;
  const nameOf = (id: string) => data.nameOf(id);
  const label = (o: (typeof options)[number]) => (o.slot === undefined ? o.text : moment(o.slot));
  const count = (o: (typeof options)[number]) =>
    o.tally && (
      <span className="meta tally">
        {standing(o.tally, kind === "Dates", nameOf)}
        {tally?.leading.includes(o.option_id) && <strong className="leading"> · leading</strong>}
      </span>
    );

  /** The vote as it stands with one option's answer set, or taken out. */
  const cast = (answers: Fields["Vote"]["answers"]) => void write.run(() => client.core.createObject(groupId, poll.id, body("Vote", { answers })));
  const answer = (id: string, given: Answer | undefined) => {
    if (kind === "Choice" && !multi) return cast(given ? [{ option_id: id, answer: given }] : []);
    const rest = options.filter((o) => o.option_id !== id && written.has(o.option_id)).map((o) => ({ option_id: o.option_id, answer: written.get(o.option_id)! }));
    cast(given ? [...rest, { option_id: id, answer: given }] : rest);
  };
  const chosen = options.filter((o) => mine(o) === "Yes").map((o) => o.text);
  // The options as their author rewrites them: the same options, by id, with other words or another moment. Votes name ids, so they stand.
  const [rewording, setRewording] = useState<Record<string, string> | undefined>();
  const reword = async (e: FormEvent) => {
    e.preventDefault();
    if (!rewording) return;
    const changed = poll.body.fields.options.map((o) => {
      const typed = rewording[o.id]?.trim() ?? "";
      if (kind === "Choice") return typed ? { ...o, text: typed } : o;
      const slot = new Date(typed).getTime();
      return Number.isNaN(slot) ? o : { ...o, slot };
    });
    if (await write.run(() => client.core.editObject(groupId, poll.id, body("Poll", { ...poll.body.fields, options: changed })))) setRewording(undefined);
  };

  return (
    <article aria-label={question}>
      <p className="text">
        <strong>{question}</strong>
      </p>
      {reads ? (
        // A viewer reads the poll: its options and how they stand, and nothing to answer with.
        <ul className="options">
          {options.map((o) => (
            <li key={o.option_id} data-option={o.option_id}>
              {label(o)} {count(o)}
            </li>
          ))}
        </ul>
      ) : kind === "Choice" ? (
        <fieldset className="options choice" disabled={off}>
          <legend className="meta">{multi ? "Choose any" : "Choose one"}</legend>
          {options.map((o) => (
            <div key={o.option_id} className="option" data-option={o.option_id}>
              <label className="check">
                {multi ? (
                  <input type="checkbox" checked={mine(o) === "Yes"} onChange={(e) => answer(o.option_id, e.target.checked ? "Yes" : undefined)} />
                ) : (
                  <input type="radio" name={`poll-${poll.id}`} checked={mine(o) === "Yes"} onChange={() => answer(o.option_id, "Yes")} />
                )}
                {o.text}
              </label>
              {count(o)}
            </div>
          ))}
        </fieldset>
      ) : (
        options.map((o) => (
          <fieldset key={o.option_id} className="options slot" disabled={off} data-option={o.option_id}>
            <legend>{label(o)}</legend>
            {ANSWERS.map(({ answer: a, label: word }) => (
              <label key={a} className="check">
                <input type="radio" name={`poll-${poll.id}-${o.option_id}`} checked={mine(o) === a} onChange={() => answer(o.option_id, a)} />
                {word}
              </label>
            ))}
            {count(o)}
          </fieldset>
        ))
      )}
      {rewording && (
        <form className="fields" onSubmit={reword} aria-label={`The options of ${question}`}>
          {[...poll.body.fields.options]
            .sort((x, y) => x.pos - y.pos)
            .map((o, i) => (
              <label key={o.id}>
                {kind === "Choice" ? `Option ${i + 1}` : `Date ${i + 1}`}
                <input type={kind === "Choice" ? "text" : "datetime-local"} value={rewording[o.id] ?? ""} onChange={(e) => setRewording({ ...rewording, [o.id]: e.target.value })} disabled={write.busy} />
              </label>
            ))}
          <span className="actions">
            <button type="submit" disabled={write.busy}>
              Save the options
            </button>
            <button type="button" className="link" onClick={() => setRewording(undefined)}>
              Cancel
            </button>
          </span>
        </form>
      )}
      {tally && <p className="meta answered">{tally.voters === 0 ? "Nobody has answered yet." : `${tally.voters} answered`}</p>}
      <p className="meta" role="status">
        {reads ? "" : !voted ? "You have not answered yet." : kind === "Choice" ? (chosen.length > 0 ? `Your answer: ${chosen.join(", ")}` : "Your answer: none of these") : "Your answers are marked."}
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
            <button type="button" className="link" onClick={() => setRewording(Object.fromEntries(poll.body.fields.options.map((o) => [o.id, kind === "Choice" ? o.text : o.slot === undefined ? "" : minuteValue(o.slot)])))} disabled={write.busy}>
              Edit the options
            </button>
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
