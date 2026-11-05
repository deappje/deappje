import type { SectionProps } from "./data";

/** A group's notes, by title. */
export function Notes({ data }: SectionProps) {
  const items = data.all("Note");
  if (items.length === 0) return <p className="notice">No notes yet.</p>;
  return (
    <ul className="list">
      {items.map((o) => (
        <li key={o.id}>{o.body.fields.title}</li>
      ))}
    </ul>
  );
}
