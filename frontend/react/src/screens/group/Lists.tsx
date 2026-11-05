import type { SectionProps } from "./data";

/** A group's todo lists. */
export function Lists({ data }: SectionProps) {
  const items = data.all("TodoList");
  if (items.length === 0) return <p className="notice">No lists yet.</p>;
  return (
    <ul className="list">
      {items.map((o) => (
        <li key={o.id}>{o.body.fields.title}</li>
      ))}
    </ul>
  );
}
