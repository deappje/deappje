import { type FormEvent, useState } from "react";
import { type CurrencyBalances, type ExpenseShare, type PoolBalances, splitExpense } from "../../core";
import { body, type Fields, type Participant, type Split, type Typed } from "../../core/objects";
import { navigate, useLinkClick } from "../../router";
import { useDerived } from "../use";
import { amountValue, formatAmount, parseAmount } from "./amounts";
import type { SectionProps } from "./data";
import { dayOf, dayTitle, dayValue, today } from "./dates";
import { Tickets } from "./Tickets";

/** What the general pool is called until a device has written it. */
const GENERAL = "General";

/**
 * A group's money: its pools, the general pool first, and one pool at its
 * own path with its expenses, its settlements and its balances. What was
 * written is shown as written: an amount, who paid, who takes part and
 * how it is split. What that comes to is the core's (`poolBalances`,
 * `expenseShares`, `splitExpense`): each one's share of an expense, who
 * owes and who is owed per currency, the payments that would settle it,
 * whether a pool is settled and may be archived. Nothing is added up
 * here.
 */
export function Money(ctx: SectionProps) {
  const onLink = useLinkClick();
  const { client, groupId, data, rest, base } = ctx;
  const money = useDerived(() => client.core.poolBalances(groupId), [client, groupId, data]);
  if (rest.length === 0) return <Pools ctx={ctx} pools={money.value} />;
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
  return <Pool ctx={ctx} poolId={rest[0]} pool={pool} standing={money.value?.find((p) => p.pool_id === rest[0])} />;
}

/** A pool's totals, one per currency: nothing is converted. */
function totals(pool: PoolBalances): string {
  return pool.currencies.map((c) => formatAmount(c.total, c.currency)).join(" + ");
}

function Pools({ ctx, pools: answered }: { ctx: SectionProps; pools: PoolBalances[] | undefined }) {
  const { client, groupId, data, write, base, reads } = ctx;
  const onLink = useLinkClick();
  const [title, setTitle] = useState("");
  // The core's order: the general pool, the open ones, the archived. The general pool has its id
  // before any device has written it, so it heads the list from the start.
  const written = answered ?? [];
  const pools = [
    ...(written.some((p) => p.general) ? [] : [{ pool_id: data.generalPoolId, title: GENERAL, archived: false, settled: true, expenses: 0, settlements: 0, currencies: [] as CurrencyBalances[] }]),
    ...written.map((p) => ({ ...p, title: p.title || (p.general ? GENERAL : "Untitled") })),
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
          <li key={p.pool_id} className={data.get(p.pool_id)?.pending ? "pending" : ""}>
            <a href={`${base}/money/${p.pool_id}`} onClick={onLink}>
              {p.title}
            </a>
            <span className="meta">{[p.currencies.length > 0 && totals(p as PoolBalances), p.expenses + p.settlements > 0 && (p.settled ? "settled" : "open"), p.archived && "archived"].filter(Boolean).join(" · ")}</span>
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

function Pool({ ctx, poolId, pool, standing }: { ctx: SectionProps; poolId: string; pool: Typed<"ExpensePool"> | undefined; standing: PoolBalances | undefined }) {
  const { client, groupId, data, write, base, reads } = ctx;
  const onLink = useLinkClick();
  const [editing, setEditing] = useState<string | undefined>();
  const expenses = data.children(poolId, "Expense").sort(newestDay);
  const settlements = data.children(poolId, "Settlement").sort(newestDay);
  // What each one bears of each expense, as the core splits it.
  const shares = useDerived(async () => new Map(await Promise.all(expenses.map(async (e) => [e.id, await client.core.expenseShares(groupId, e.id)] as const))), [client, groupId, poolId, data]);
  const edited = data.one(editing, "Expense");
  const nameOf = (id: string) => data.nameOf(id);
  const title = pool?.body.fields.title || (poolId === data.generalPoolId ? GENERAL : "Untitled");

  /** The general pool is written by the first device that needs it, and the writing is the core's (`ensureGeneralPool`). */
  const ensurePool = async () => {
    if (!pool && poolId === data.generalPoolId) await client.core.ensureGeneralPool(groupId);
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
                  <Shares shares={shares.value?.get(e.id)} currency={f.currency} nameOf={nameOf} />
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
      {standing && <Standing ctx={ctx} poolId={poolId} pool={pool} standing={standing} ensurePool={ensurePool} />}
      {/* Keyed by what it edits: another expense, or none, is another form. */}
      {!reads && <ExpenseForm key={edited?.id ?? "new"} ctx={ctx} poolId={poolId} expense={edited} ensurePool={ensurePool} onDone={() => setEditing(undefined)} />}
      {!reads && <SettlementForm ctx={ctx} poolId={poolId} ensurePool={ensurePool} />}
      {pool && !reads && (
        <p className="actions">
          {pool.body.fields.archived && (
            <button type="button" className="link" onClick={() => void write.run(() => client.core.editObject(groupId, poolId, body("ExpensePool", { ...pool.body.fields, archived: false })))} disabled={write.busy}>
              Bring the pool back
            </button>
          )}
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

/** What each one bears of an expense, as the core answered; nothing until it has. */
function Shares({ shares, currency, nameOf }: { shares: ExpenseShare[] | undefined; currency: string; nameOf: (id: string) => string }) {
  if (!shares || shares.length === 0) return null;
  return <p className="meta shares">Each one's share: {shares.map((s) => `${nameOf(s.user_id)} ${formatAmount(s.amount, currency)}`).join(" · ")}</p>;
}

/**
 * A pool's standing as the core derives it: per currency what was spent,
 * where each one stands, and the payments that would settle it. "Settle
 * up" writes those payments down as settlements, one at a time or all of
 * them: a settlement records a payment made outside the app. A pool the
 * core calls archivable is offered to be archived.
 */
function Standing({ ctx, poolId, pool, standing, ensurePool }: { ctx: SectionProps; poolId: string; pool: Typed<"ExpensePool"> | undefined; standing: PoolBalances; ensurePool: () => Promise<void> }) {
  const { client, groupId, data, write, reads } = ctx;
  const nameOf = (id: string) => data.nameOf(id);
  const settle = (currency: string, transfers: { from: string; to: string; amount: number }[]) =>
    void write.run(async () => {
      await ensurePool();
      const date = dayOf(today()) ?? 0;
      for (const t of transfers) await client.core.createObject(groupId, poolId, body("Settlement", { from: t.from, to: t.to, amount: t.amount, currency, date }));
    });

  return (
    <section className="standing" aria-label="Balances">
      <h4>Balances</h4>
      {standing.currencies.map((c) => (
        <div key={c.currency} className="currency">
          <p className="meta">{formatAmount(c.total, c.currency)} spent in all</p>
          <ul className="list" aria-label={`Balances in ${c.currency}`}>
            {c.balances.map((b) => (
              <li key={b.user_id}>
                <div>
                  <p className="balance">
                    <strong>{nameOf(b.user_id)}</strong> {b.net > 0 ? `is owed ${formatAmount(b.net, c.currency)}` : b.net < 0 ? `owes ${formatAmount(-b.net, c.currency)}` : "is even"}
                  </p>
                  <p className="meta">
                    paid {formatAmount(b.paid, c.currency)} · share {formatAmount(b.share, c.currency)}
                    {b.sent !== 0 && ` · handed over ${formatAmount(b.sent, c.currency)}`}
                    {b.received !== 0 && ` · received ${formatAmount(b.received, c.currency)}`}
                  </p>
                </div>
              </li>
            ))}
          </ul>
          {c.settle_up.length > 0 && (
            <>
              <h4>Settle up</h4>
              <ul className="list" aria-label={`Settle up in ${c.currency}`}>
                {c.settle_up.map((t) => {
                  const what = `${nameOf(t.from)} pays ${nameOf(t.to)} ${formatAmount(t.amount, c.currency)}`;
                  return (
                    <li key={`${t.from}/${t.to}`}>
                      <span>{what}</span>
                      {!reads && (
                        <button type="button" className="link" onClick={() => settle(c.currency, [t])} aria-label={`Write down that ${what}`} disabled={write.busy}>
                          Paid: write it down
                        </button>
                      )}
                    </li>
                  );
                })}
              </ul>
              {!reads && c.settle_up.length > 1 && (
                <p className="actions">
                  <button type="button" className="link" onClick={() => settle(c.currency, c.settle_up)} disabled={write.busy}>
                    All of these were paid: write them down
                  </button>
                </p>
              )}
            </>
          )}
        </div>
      ))}
      {standing.settled && standing.expenses + standing.settlements > 0 && <p className="notice">Everyone is even in this pool.</p>}
      {standing.skipped.length > 0 && <p className="notice-error">Left out of the balances, because what they hold does not add up: {standing.skipped.map((id) => splitTitle(data.get(id))).join(", ")}.</p>}
      {standing.archivable && !reads && pool && (
        <p className="actions">
          <button type="button" onClick={() => void write.run(() => client.core.editObject(groupId, poolId, body("ExpensePool", { ...pool.body.fields, archived: true })))} disabled={write.busy}>
            Archive the pool
          </button>
          <span className="meta">It is settled: archived, it moves below the pools in use.</span>
        </p>
      )}
    </section>
  );
}

/** What to call an entry the balances left out. */
function splitTitle(o: ReturnType<SectionProps["data"]["get"]>): string {
  return o && o.body.type === "Expense" ? ((o.body.fields as Fields["Expense"]).description || "an expense") : "a settlement";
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

  /** The expense the form holds now, or what keeps it from being one. */
  const read = (): Fields["Expense"] | string => {
    const code = currency.trim().toUpperCase();
    const total = parseAmount(amount, code);
    const day = dayOf(date);
    if (total === undefined || total <= 0) return "The amount is not an amount.";
    if (day === undefined) return "The expense needs a date.";
    const participants: Participant[] = [];
    for (const person of people) {
      const typed = parts[person.id];
      if (typed === undefined) continue;
      if (how === "Equal") {
        participants.push({ user_id: person.id, share: 0 });
      } else if (how === "Weights") {
        const weight = typed.trim() === "" ? 1 : Number(typed);
        if (!Number.isInteger(weight) || weight < 1) return `The weight of ${person.name} is not a whole number.`;
        participants.push({ user_id: person.id, share: weight });
      } else {
        const share = parseAmount(typed, code);
        if (share === undefined) return `The share of ${person.name} is not an amount.`;
        participants.push({ user_id: person.id, share });
      }
    }
    if (participants.length === 0) return "Somebody has to take part.";
    return { amount: total, currency: code, paid_by: paidBy, participants, split: how, kind: tickets ? "Ticket" : "Expense", description: description.trim(), date: day };
  };

  // What each one would bear, before anything is written: the core's split of the form as it stands, none while it is no expense yet.
  const now = read();
  let preview: ExpenseShare[] = [];
  if (typeof now !== "string") {
    try {
      preview = splitExpense(now as unknown as Record<string, unknown>);
    } catch {
      preview = [];
    }
  }

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const fields = read();
    if (typeof fields === "string") return setProblem(fields);
    setProblem(undefined);
    const value = body("Expense", fields);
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
      <p className="meta shares" role="status" aria-label="Each one's share">
        {preview.length > 0 && typeof now !== "string" ? `Each one's share: ${preview.map((p) => `${data.nameOf(p.user_id)} ${formatAmount(p.amount, now.currency)}`).join(" · ")}` : ""}
      </p>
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
