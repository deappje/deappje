import { type FormEvent, useState } from "react";
import { Qr } from "../../media/Qr";
import type { SectionProps } from "./data";
import { DAY } from "./dates";

const ROLES = [
  { role: "member", label: "Member: reads and writes" },
  { role: "viewer", label: "Viewer: reads only" },
  { role: "admin", label: "Admin: also manages the members" },
];

const EXPIRIES = [
  { days: 0, label: "Never" },
  { days: 1, label: "In a day" },
  { days: 7, label: "In a week" },
  { days: 30, label: "In 30 days" },
];

/**
 * Invites someone: the role they get, when the link stops working and how
 * often it works, then the link, its QR and a way to hand it on. The part
 * of the link after # is the invite's secret: it vouches for the joining
 * device to the members and never reaches the server.
 */
export function Invite({ client, groupId, data, write }: SectionProps) {
  const [role, setRole] = useState("member");
  const [days, setDays] = useState(0);
  const [uses, setUses] = useState("");
  const [link, setLink] = useState<string | undefined>();
  const [copied, setCopied] = useState(false);
  const [problem, setProblem] = useState<string | undefined>();

  const create = async (e: FormEvent) => {
    e.preventDefault();
    const most = uses.trim() === "" ? 0 : Number(uses);
    if (!Number.isInteger(most) || most < 0) return setProblem("How often is a whole number, or empty for any number of times.");
    setProblem(undefined);
    setCopied(false);
    await write.run(async () => {
      const path = await client.core.createInvite(groupId, role, days === 0 ? 0 : Date.now() + days * DAY, most);
      setLink(window.location.origin + path);
    });
  };

  const copy = async () => {
    if (!link) return;
    try {
      await navigator.clipboard.writeText(link);
      setCopied(true);
    } catch {
      setProblem("The browser did not let the link be copied; select it instead.");
    }
  };

  // The share sheet where the platform has one; a rejection is the person closing it.
  const share = () => void navigator.share({ url: link }).catch(() => {});

  // Inviting is an admin's: the server takes an invite from nobody else.
  if (data.group && data.group.role !== "admin") return <p className="notice">An admin of the group invites. Ask one of them for a link.</p>;

  return (
    <>
      <form className="fields plain" onSubmit={create} aria-label="A new invite">
        <label>
          They join as
          <select value={role} onChange={(e) => setRole(e.target.value)} disabled={write.busy}>
            {ROLES.map((r) => (
              <option key={r.role} value={r.role}>
                {r.label}
              </option>
            ))}
          </select>
        </label>
        <label>
          The link stops working
          <select value={days} onChange={(e) => setDays(Number(e.target.value))} disabled={write.busy}>
            {EXPIRIES.map((x) => (
              <option key={x.days} value={x.days}>
                {x.label}
              </option>
            ))}
          </select>
        </label>
        <label>
          How often it works (empty: any number of times)
          <input value={uses} onChange={(e) => setUses(e.target.value)} inputMode="numeric" disabled={write.busy} />
        </label>
        {problem && (
          <p className="notice-error" role="alert">
            {problem}
          </p>
        )}
        <span className="actions">
          <button type="submit" disabled={write.busy}>
            Create the invite
          </button>
        </span>
      </form>
      {link && (
        <div className="invite">
          <h3>The invite</h3>
          <p>
            <code>{link}</code>
          </p>
          <p className="meta">Hand it to the person you invite, and to nobody else. The part after # never reaches the server.</p>
          <Qr text={link} label="QR code of the invite link" />
          <p className="actions">
            {typeof navigator.clipboard?.writeText === "function" && (
              <button type="button" onClick={() => void copy()}>
                Copy the link
              </button>
            )}
            {typeof navigator.share === "function" && (
              <button type="button" onClick={share}>
                Share
              </button>
            )}
            <span className="meta" role="status">
              {copied ? "Copied." : ""}
            </span>
          </p>
        </div>
      )}
    </>
  );
}
