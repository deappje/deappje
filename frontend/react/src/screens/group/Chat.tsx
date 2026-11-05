import type { SectionProps } from "./data";

/** A group's chat: its messages, oldest first. */
export function Chat({ data }: SectionProps) {
  const items = data.all("Message");
  if (items.length === 0) return <p className="notice">No messages yet.</p>;
  return (
    <ul className="list">
      {items.map((o) => (
        <li key={o.id}>{o.body.fields.text}</li>
      ))}
    </ul>
  );
}
