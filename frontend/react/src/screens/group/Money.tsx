import { type FormEvent, useState } from "react";
import { body, type Fields, type Participant, type Split, type Typed } from "../../core/objects";
import { navigate, useLinkClick } from "../../router";
import { amountValue, formatAmount, parseAmount } from "./amounts";
import type { SectionProps } from "./data";
import { dayOf, dayTitle, dayValue, today } from "./dates";
import { Tickets } from "./Tickets";

/** What the general pool is called until a device has written it. */
const GENERAL = "General";

/**
 * A group's money: its pools, the general pool first, and one pool at its
 * own path with its expenses and its settlements. What is shown is what
 * was written: an amount, who paid, who takes part and how it is split.
 * Who owes whom is the core's balance derivation and is shown, with
 * "settle up", when the core has it; nothing is added up here.
 */
export function Money(ctx: SectionProps) {
  const onLink = useLinkClick();
  const { data, rest, base } = ctx;
  if (rest.length === 0) return <Pools {...ctx} />;
  const pool = data.one(rest[0], "ExpensePool");
  // The general pool has its id before any device has written it: every expense has a pool.
  if (!pool && rest[0] !== data.generalPoolId) {
    return (
      <p className="notice">
        This pool is not here (any more).{" "}
        <a href={`${base}/money`} onClick={onLink}>
          Back to the pools
        </a>
      </p>
    );
  }
  return <Pool ctx={ctx} poolId={rest[0]} pool={pool} />;
}

function Pools({ client, groupId, data, write, base, reads }: SectionProps) {
  const onLink = useLinkClick();
  const [title, setTitle] = useState("");
  const written = data.all("ExpensePool");
  const general = written.find((p) => p.id === data.generalPoolId);
  const others = written.filter((p) => p.id !== data.generalPoolId);
  // The general pool first, then the others as they were made, the archived ones after those in use.
  const pools = [
    { id: data.generalPoolId, title: general?.body.fields.title || GENERAL, archived: general?.body.fields.archived ?? false, pending: general?.pending ?? false },
    ...[...others.filter((p) => !p.body.fields.archived), ...others.filter((p) => p.body.fields.archived)].map((p) => ({ id: p.id, title: p.body.fields.title || "Untitled", archived: p.body.fields.archived, pending: p.pending })),
  ];

  const create = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = title.trim();
    if (!trimmed) return;
    if (await write.run(() => client.core.createObject(groupId, undefined, body("ExpensePool", { title: trimmed, archived: false })))) setTitle("");
  };

  return (
    <>
      <ul className="list">
        {pools.map((p) => (
          <li key={p.id} className={p.pending ? "pending" : ""}>
            <a href={`${base}/money/${p.id}`} onClick={onLink}>
              {p.title}
            </a>
            <span className="meta">{p.archived ? "archived" : ""}</span>
          </li>
        ))}
      </ul>
      {!reads && (
        <form className="row" onSubmit={create}>
          <input value={title} onChange={(e) => setTitle(e.target.value)} placeholder="A new pool's title" aria-label="A new pool's title" disabled={write.busy} />
          <button type="submit" disabled={write.busy || !title.trim()}>
            Create
          </button>
        </form>
      )}
    </>
  );
}

/** How an expense is split, in the words of what was written. */
function splitText(expense: Fields["Expense"], nameOf: (id: string) => string): string {
  const who = expense.participants.map((p) => nameOf(p.user_id));
  if (expense.kind === "Ticket") return `tickets for ${who.join(", ")}`;
  if (expense.split === "Weights") return `by weight: ${expense.participants.map((p) => `${nameOf(p.user_id)} ${p.share}`).join(", ")}`;
  if (expense.split === "Exact") return expense.participants.map((p) => `${nameOf(p.user_id)} ${formatAmount(p.share, expense.currency)}`).join(", ");
  return `split equally: ${who.join(", ")}`;
}

function newestDay<T extends { body: { fields: { date: number } }; authored_at_ms: number }>(a: T, b: T): number {
  return b.body.fields.date - a.body.fields.date || b.authored_at_ms - a.authored_at_ms;
}

function Pool({ ctx, poolId, pool }: { ctx: SectionProps; poolId: string; pool: Typed<"ExpensePool"> | undefined }) {
  const { client, groupId, data, write, base, reads } = ctx;
  const onLink = useLinkClick();
  const [editing, setEditing] = useState<string | undefined>();
  const expenses = data.children(poolId, "Expense").sort(newestDay);
  const settlements = data.children(poolId, "Settlement").sort(newestDay);
  const edited = data.one(editing, "Expense");
  const nameOf = (id: string) => data.nameOf(id);
  const title = pool?.body.fields.title || (poolId === data.generalPoolId ? GENERAL : "Untitled");

  /** The general pool is written by the first device that needs it. */
  const ensurePool = async () => {
    if (!pool) await client.core.createObjectWithId(groupId, poolId, undefined, body("ExpensePool", { title: GENERAL, archived: false }));
  };

  const remove = async () => {
    if (await write.run(() => client.core.deleteObject(groupId, poolId))) navigate(`${base}/money`, true);
  };

  return (
    <>
      <p className="meta">
        <a href={`${base}/money`} onClick={onLink}>
          Pools
        </a>
      </p>
      <h3>
        {title}
        {pool?.body.fields.archived && <span className="meta"> (archived)</span>}
      </h3>
      {expenses.length === 0 ? (
        <p className="notice">No expenses in this pool yet.</p>
      ) : (
        <ul className="list entries" aria-label="Expenses">
          {expenses.map((e) => {
            const f = e.body.fields;
            const what = f.description || "An expense";
            return (
              <li key={e.id} className={e.pending ? "pending" : ""}>
                <div>
                  <strong>{what}</strong> <span className="amount">{formatAmount(f.amount, f.currency)}</span>
                  <p className="meta">
                    {dayTitle(dayValue(f.date))} · paid by {nameOf(f.paid_by)} · {splitText(f, nameOf)}
                  </p>
                </div>
                {!reads && (
                  <span className="actions">
                    <button type="button" className="link" onClick={() => setEditing(e.id)} aria-label={`Edit ${what}`} disabled={write.busy}>
                      Edit
                    </button>
                    <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, e.id))} aria-label={`Delete ${what}`} disabled={write.busy}>
                      Delete
                    </button>
                  </span>
                )}
                {f.kind === "Ticket" && <Tickets ctx={ctx} expense={e} />}
              </li>
            );
          })}
        </ul>
      )}
      {settlements.length > 0 && (
        <>
          <h4>Settlements</h4>
          <ul className="list entries" aria-label="Settlements">
            {settlements.map((s) => {
              const f = s.body.fields;
              const what = `${nameOf(f.from)} paid ${nameOf(f.to)}`;
              return (
                <li key={s.id} className={s.pending ? "pending" : ""}>
                  <div>
                    <strong>{what}</strong> <span className="amount">{formatAmount(f.amount, f.currency)}</span>
                    <p className="meta">{dayTitle(dayValue(f.date))}</p>
                  </div>
                  {/* A settlement is never edited: it is taken back and made again. */}
                  {!reads && (
                    <span className="actions">
                      <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, s.id))} aria-label={`Take back that ${what}`} disabled={write.busy}>
                        Take back
                      </button>
                    </span>
                  )}
                </li>
              );
            })}
          </ul>
        </>
      )}
      {/* Keyed by what it edits: another expense, or none, is another form. */}
      {!reads && <ExpenseForm key={edited?.id ?? "new"} ctx={ctx} poolId={poolId} expense={edited} ensurePool={ensurePool} onDone={() => setEditing(undefined)} />}
      {!reads && <SettlementForm ctx={ctx} poolId={poolId} ensurePool={ensurePool} />}
      {pool && !reads && (
        <p className="actions">
          <button type="button" className="link" onClick={() => void write.run(() => client.core.editObject(groupId, poolId, body("ExpensePool", { ...pool.body.fields, archived: !pool.body.fields.archived })))} disabled={write.busy}>
            {pool.body.fields.archived ? "Bring the pool back" : "Archive the pool"}
          </button>
          {poolId !== data.generalPoolId && (
            <button type="button" className="link" onClick={() => void remove()} disabled={write.busy}>
              Delete the pool
            </button>
          )}
        </p>
      )}
    </>
  );
}

const SPLITS: { split: Split; label: string }[] = [
  { split: "Equal", label: "Equally" },
  { split: "Weights", label: "By weight" },
  { split: "Exact", label: "Exact amounts" },
];

function ExpenseForm({ ctx, poolId, expense, ensurePool, onDone }: { ctx: SectionProps; poolId: string; expense: Typed<"Expense"> | undefined; ensurePool: () => Promise<void>; onDone: () => void }) {
  const { client, groupId, userId, data, write } = ctx;
  const was = expense?.body.fields;
  // Whoever takes part already stays on the form, a member or not any more.
  const people = [...data.people, ...(was?.participants ?? []).filter((p) => !data.people.some((m) => m.id === p.user_id)).map((p) => ({ id: p.user_id, name: data.nameOf(p.user_id) }))];
  const [description, setDescription] = useState(was?.description ?? "");
  const [currency, setCurrency] = useState(was?.currency ?? "EUR");
  const [amount, setAmount] = useState(was ? amountValue(was.amount, was.currency) : "");
  const [paidBy, setPaidBy] = useState(was?.paid_by ?? userId);
  const [date, setDate] = useState(was ? dayValue(was.date) : today());
  const [tickets, setTickets] = useState(was?.kind === "Ticket");
  const [split, setSplit] = useState<Split>(was?.split ?? "Equal");
  // Who takes part, and what each one's field says: a weight, or an exact amount.
  const [parts, setParts] = useState<Record<string, string | undefined>>(() => {
    if (!was) return Object.fromEntries(people.map((p) => [p.id, ""]));
    return Object.fromEntries(was.participants.map((p) => [p.user_id, was.split === "Exact" ? amountValue(p.share, was.currency) : was.split === "Weights" ? String(p.share) : ""]));
  });
  const [problem, setProblem] = useState<string | undefined>();
  const how: Split = tickets ? "Equal" : split;

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const code = currency.trim().toUpperCase();
    const total = parseAmount(amount, code);
    const day = dayOf(date);
    if (total === undefined || total <= 0) return setProblem("The amount is not an amount.");
    if (day === undefined) return setProblem("The expense needs a date.");
    const participants: Participant[] = [];
    for (const person of people) {
      const typed = parts[person.id];
      if (typed === undefined) continue;
      if (how === "Equal") {
        participants.push({ user_id: person.id, share: 0 });
      } else if (how === "Weights") {
        const weight = typed.trim() === "" ? 1 : Number(typed);
        if (!Number.isInteger(weight) || weight < 1) return setProblem(`The weight of ${person.name} is not a whole number.`);
        participants.push({ user_id: person.id, share: weight });
      } else {
        const share = parseAmount(typed, code);
        if (share === undefined) return setProblem(`The share of ${person.name} is not an amount.`);
        participants.push({ user_id: person.id, share });
      }
    }
    if (participants.length === 0) return setProblem("Somebody has to take part.");
    setProblem(undefined);
    const value = body("Expense", { amount: total, currency: code, paid_by: paidBy, participants, split: how, kind: tickets ? "Ticket" : "Expense", description: description.trim(), date: day });
    const saved = await write.run(async () => {
      if (expense) return client.core.editObject(groupId, expense.id, value);
      await ensurePool();
      return client.core.createObject(groupId, poolId, value);
    });
    if (!saved) return;
    if (expense) {
      onDone();
    } else {
      setDescription("");
      setAmount("");
      setParts(Object.fromEntries(Object.entries(parts).map(([id, v]) => [id, v === undefined ? undefined : ""])));
    }
  };

  const name = expense ? `Edit ${was?.description || "the expense"}` : "A new expense";
  return (
    <form className="fields" onSubmit={submit} aria-label={name}>
      <h3>{name}</h3>
      <label>
        What for
        <input value={description} onChange={(e) => setDescription(e.target.value)} disabled={write.busy} />
      </label>
      <label>
        Amount
        <input value={amount} onChange={(e) => setAmount(e.target.value)} inputMode="decimal" disabled={write.busy} />
      </label>
      <label>
        Currency
        <input value={currency} onChange={(e) => setCurrency(e.target.value)} maxLength={3} disabled={write.busy} />
      </label>
      <label>
        Paid by
        <select value={paidBy} onChange={(e) => setPaidBy(e.target.value)} disabled={write.busy}>
          {!people.some((p) => p.id === paidBy) && <option value={paidBy}>{data.nameOf(paidBy)}</option>}
          {people.map((p) => (
            <option key={p.id} value={p.id}>
              {p.name}
            </option>
          ))}
        </select>
      </label>
      <label>
        Date
        <input type="date" value={date} onChange={(e) => setDate(e.target.value)} disabled={write.busy} />
      </label>
      <label className="check">
        <input type="checkbox" checked={tickets} onChange={(e) => setTickets(e.target.checked)} disabled={write.busy} />
        Tickets, one for each who takes part
      </label>
      <label>
        Split
        <select value={how} onChange={(e) => setSplit(e.target.value as Split)} disabled={write.busy || tickets}>
          {SPLITS.map((s) => (
            <option key={s.split} value={s.split}>
              {s.label}
            </option>
          ))}
        </select>
      </label>
      <fieldset disabled={write.busy}>
        <legend>Who takes part</legend>
        {people.map((p) => (
          <span key={p.id} className="actions">
            <label className="check">
              <input type="checkbox" checked={parts[p.id] !== undefined} onChange={(e) => setParts({ ...parts, [p.id]: e.target.checked ? "" : undefined })} />
              {p.name}
            </label>
            {how !== "Equal" && parts[p.id] !== undefined && (
              <input
                value={parts[p.id]}
                onChange={(e) => setParts({ ...parts, [p.id]: e.target.value })}
                inputMode={how === "Weights" ? "numeric" : "decimal"}
                placeholder={how === "Weights" ? "1" : "0.00"}
                aria-label={how === "Weights" ? `Weight of ${p.name}` : `Share of ${p.name}`}
                size={8}
              />
            )}
          </span>
        ))}
      </fieldset>
      {problem && (
        <p className="notice-error" role="alert">
          {problem}
        </p>
      )}
      <span className="actions">
        <button type="submit" disabled={write.busy}>
          {expense ? "Save the expense" : "Add the expense"}
        </button>
        {expense && (
          <button type="button" onClick={onDone}>
            Cancel
          </button>
        )}
      </span>
    </form>
  );
}

function SettlementForm({ ctx, poolId, ensurePool }: { ctx: SectionProps; poolId: string; ensurePool: () => Promise<void> }) {
  const { client, groupId, userId, data, write } = ctx;
  const people = data.people;
  const [from, setFrom] = useState(userId);
  const [to, setTo] = useState("");
  const [amount, setAmount] = useState("");
  const [currency, setCurrency] = useState("EUR");
  const [date, setDate] = useState(today());
  const [problem, setProblem] = useState<string | undefined>();

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const code = currency.trim().toUpperCase();
    const paid = parseAmount(amount, code);
    const day = dayOf(date);
    if (!to) return setProblem("Choose who was paid.");
    if (paid === undefined || paid <= 0) return setProblem("The amount is not an amount.");
    if (day === undefined) return setProblem("The settlement needs a date.");
    setProblem(undefined);
    const saved = await write.run(async () => {
      await ensurePool();
      await client.core.createObject(groupId, poolId, body("Settlement", { from, to, amount: paid, currency: code, date: day }));
    });
    if (saved) setAmount("");
  };

  return (
    <form className="fields" onSubmit={submit} aria-label="A settlement">
      <h3>A settlement</h3>
      <p className="meta">A payment made outside the app, written down here. No money moves.</p>
      <label>
        Who paid
        <select value={from} onChange={(e) => setFrom(e.target.value)} disabled={write.busy}>
          {!people.some((p) => p.id === from) && <option value={from}>{data.nameOf(from)}</option>}
          {people.map((p) => (
            <option key={p.id} value={p.id}>
              {p.name}
            </option>
          ))}
        </select>
      </label>
      <label>
        Who was paid
        <select value={to} onChange={(e) => setTo(e.target.value)} disabled={write.busy}>
          <option value="">Choose…</option>
          {people.map((p) => (
            <option key={p.id} value={p.id}>
              {p.name}
            </option>
          ))}
        </select>
      </label>
      <label>
        Amount paid
        <input value={amount} onChange={(e) => setAmount(e.target.value)} inputMode="decimal" disabled={write.busy} />
      </label>
      <label>
        In
        <input value={currency} onChange={(e) => setCurrency(e.target.value)} maxLength={3} disabled={write.busy} />
      </label>
      <label>
        Paid on
        <input type="date" value={date} onChange={(e) => setDate(e.target.value)} disabled={write.busy} />
      </label>
      {problem && (
        <p className="notice-error" role="alert">
          {problem}
        </p>
      )}
      <span className="actions">
        <button type="submit" disabled={write.busy}>
          Write the settlement down
        </button>
      </span>
    </form>
  );
}
