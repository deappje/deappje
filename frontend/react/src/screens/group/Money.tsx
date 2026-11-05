import type { SectionProps } from "./data";

/** A group's expense pools. */
export function Money({ data }: SectionProps) {
  const items = data.all("ExpensePool");
  if (items.length === 0) return <p className="notice">No expenses yet.</p>;
  return (
    <ul className="list">
      {items.map((o) => (
        <li key={o.id}>{o.body.fields.title}</li>
      ))}
    </ul>
  );
}
