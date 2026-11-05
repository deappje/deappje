import type { SectionProps } from "./data";

/** A group's events. */
export function Calendar({ data }: SectionProps) {
  const items = data.all("Event");
  if (items.length === 0) return <p className="notice">Nothing planned yet.</p>;
  return (
    <ul className="list">
      {items.map((o) => (
        <li key={o.id}>{o.body.fields.title}</li>
      ))}
    </ul>
  );
}
