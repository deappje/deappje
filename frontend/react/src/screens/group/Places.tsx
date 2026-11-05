import type { SectionProps } from "./data";

/** A group's venues. */
export function Places({ data }: SectionProps) {
  const items = data.all("Venue");
  if (items.length === 0) return <p className="notice">No places yet.</p>;
  return (
    <ul className="list">
      {items.map((o) => (
        <li key={o.id}>{o.body.fields.name}</li>
      ))}
    </ul>
  );
}
