/**
 * How many things in a group, or in one of its sections, changed since
 * this device last looked: the core's count (`unreadCounts`, `unread`),
 * drawn. Nothing for none.
 */
export function Unread({ count }: { count: number | undefined }) {
  if (!count) return null;
  return (
    <span className="badge">
      {count}
      <span className="sr-only"> unread</span>
    </span>
  );
}
