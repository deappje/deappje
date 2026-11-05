import type { SectionProps } from "./data";

/** A group's polls. */
export function Polls({ data }: SectionProps) {
  const items = data.all("Poll");
  if (items.length === 0) return <p className="notice">No polls yet.</p>;
  return (
    <ul className="list">
      {items.map((o) => (
        <li key={o.id}>{o.body.fields.question}</li>
      ))}
    </ul>
  );
}
