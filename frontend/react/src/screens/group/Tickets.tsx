import { type FormEvent, useEffect, useState } from "react";
import { describeError, isClientClosed } from "../../core";
import { body, type FileRef, type ShareStatus, type Typed } from "../../core/objects";
import { uploadPicked } from "../../media/attach";
import { imageType } from "../../media/show";
import type { SectionProps } from "./data";

const STATUSES: { status: ShareStatus; label: string }[] = [
  { status: "Held", label: "held" },
  { status: "Offered", label: "offered" },
  { status: "Used", label: "used" },
];

/** What a ticket's bytes are: a PDF, or an image; otherwise a file to save. */
function fileType(bytes: Uint8Array): string {
  if (bytes[0] === 0x25 && bytes[1] === 0x50 && bytes[2] === 0x44 && bytes[3] === 0x46) return "application/pdf";
  return imageType(bytes);
}

/**
 * The shares of a ticket expense: one per person, each with its holder (a
 * member, or a name for someone who is not in the app), where it stands
 * and its file. A transfer is the holder changed and, on the expense, the
 * one who takes part changed with it (06-object-types.md, type 42).
 */
export function Tickets({ ctx, expense }: { ctx: SectionProps; expense: Typed<"Expense"> }) {
  const { client, groupId, data, write, reads } = ctx;
  const shares = data.children(expense.id, "TicketShare");
  const what = expense.body.fields.description || "the tickets";
  const [holder, setHolder] = useState("");
  const [guest, setGuest] = useState("");
  const [file, setFile] = useState<File | undefined>();
  const [round, setRound] = useState(0);
  const holderOf = (share: Typed<"TicketShare">) => (share.body.fields.holder_user_id ? data.nameOf(share.body.fields.holder_user_id) : share.body.fields.holder_name);

  const handOut = async (e: FormEvent) => {
    e.preventDefault();
    if (!holder || (holder === "guest" && !guest.trim())) return;
    const fields = holder === "guest" ? { holder_name: guest.trim(), status: "Held" as const } : { holder_user_id: holder, holder_name: "", status: "Held" as const };
    const made = await write.run(async () => {
      const id = await client.core.createObject(groupId, expense.id, body("TicketShare", fields));
      if (!file) return;
      try {
        await client.core.editObject(groupId, id, body("TicketShare", { ...fields, file: await uploadPicked(client.core, groupId, id, "file", file) }));
      } catch (e) {
        // A share whose file did not get through is taken back, to be handed out again whole.
        await client.core.deleteObject(groupId, id).catch(() => {});
        throw e;
      }
    });
    if (made) {
      setHolder("");
      setGuest("");
      setFile(undefined);
      setRound(round + 1);
    }
  };

  const transfer = (share: Typed<"TicketShare">, to: string) =>
    void write.run(async () => {
      const from = share.body.fields.holder_user_id;
      await client.core.editObject(groupId, share.id, body("TicketShare", { ...share.body.fields, holder_user_id: to, holder_name: "" }));
      // The ticket's part of the expense goes with it, when the one it leaves took part and the one it reaches did not.
      const { participants } = expense.body.fields;
      if (from && participants.some((p) => p.user_id === from) && !participants.some((p) => p.user_id === to)) {
        await client.core.editObject(groupId, expense.id, body("Expense", { ...expense.body.fields, participants: participants.map((p) => (p.user_id === from ? { ...p, user_id: to } : p)) }));
      }
    });

  const attach = (share: Typed<"TicketShare">, picked: File | undefined) => {
    if (!picked) return;
    void write.run(async () => client.core.editObject(groupId, share.id, body("TicketShare", { ...share.body.fields, file: await uploadPicked(client.core, groupId, share.id, "file", picked) })));
  };

  return (
    <div className="tickets">
      {shares.length === 0 ? (
        <p className="notice">No ticket handed out yet.</p>
      ) : (
        <ul aria-label={`Tickets of ${what}`}>
          {shares.map((share) => {
            const who = holderOf(share);
            const f = share.body.fields;
            return (
              <li key={share.id} className={share.pending ? "pending" : ""}>
                <strong>{who}</strong>
                <span className="actions">
                  {reads && <span className="meta">{STATUSES.find((s) => s.status === f.status)?.label}</span>}
                  {!reads && (
                    <select value={f.holder_user_id ?? ""} onChange={(e) => e.target.value && transfer(share, e.target.value)} aria-label={`Holder of the ticket of ${who}`} disabled={write.busy}>
                      {(!f.holder_user_id || !data.people.some((p) => p.id === f.holder_user_id)) && <option value={f.holder_user_id ?? ""}>{who}</option>}
                      {data.people.map((p) => (
                        <option key={p.id} value={p.id}>
                          {p.name}
                        </option>
                      ))}
                    </select>
                  )}
                  {!reads && (
                    <select value={f.status} onChange={(e) => void write.run(() => client.core.editObject(groupId, share.id, body("TicketShare", { ...f, status: e.target.value as ShareStatus })))} aria-label={`Where the ticket of ${who} stands`} disabled={write.busy}>
                      {STATUSES.map((s) => (
                        <option key={s.status} value={s.status}>
                          {s.label}
                        </option>
                      ))}
                    </select>
                  )}
                  {f.file ? <TicketFile ctx={ctx} shareId={share.id} file={f.file} who={who} /> : <span className="meta">no file yet</span>}
                  {!reads && (
                    <>
                      <label className="pick">
                        {f.file ? "Another file" : "Its file"}
                        <input type="file" onChange={(e) => attach(share, e.target.files?.[0])} aria-label={`The file of the ticket of ${who}`} disabled={write.busy} />
                      </label>
                      <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, share.id))} aria-label={`Take back the ticket of ${who}`} disabled={write.busy}>
                        Take back
                      </button>
                    </>
                  )}
                </span>
              </li>
            );
          })}
        </ul>
      )}
      {!reads && (
        <form className="row" onSubmit={handOut} aria-label={`Hand out a ticket of ${what}`}>
          <select value={holder} onChange={(e) => setHolder(e.target.value)} aria-label="Who gets the ticket" disabled={write.busy}>
            <option value="">Who gets a ticket…</option>
            {data.people.map((p) => (
              <option key={p.id} value={p.id}>
                {p.name}
              </option>
            ))}
            <option value="guest">Someone who is not in the app</option>
          </select>
          {holder === "guest" && <input value={guest} onChange={(e) => setGuest(e.target.value)} placeholder="Their name" aria-label="Their name" disabled={write.busy} />}
          <label className="pick">
            The ticket's file
            <input key={round} type="file" onChange={(e) => setFile(e.target.files?.[0])} disabled={write.busy} />
          </label>
          <button type="submit" disabled={write.busy || !holder || (holder === "guest" && !guest.trim())}>
            Hand out
          </button>
        </form>
      )}
    </div>
  );
}

/**
 * A ticket's file: fetched and decrypted by the core when asked for, then
 * a link the browser opens. The Blob URL lives as long as the link.
 */
function TicketFile({ ctx, shareId, file, who }: { ctx: SectionProps; shareId: string; file: FileRef; who: string }) {
  const { client, groupId } = ctx;
  const [url, setUrl] = useState<string | undefined>();
  const [fetching, setFetching] = useState(false);
  const [error, setError] = useState<string | undefined>();
  const hash = file.sha256.join();

  // Another file in the slot is another link.
  useEffect(() => {
    setUrl(undefined);
  }, [hash]);
  useEffect(() => () => void (url && URL.revokeObjectURL(url)), [url]);

  const fetch = async () => {
    setFetching(true);
    try {
      const bytes = await client.core.downloadFile(groupId, shareId, file);
      setUrl(URL.createObjectURL(new Blob([bytes as Uint8Array<ArrayBuffer>], { type: fileType(bytes) })));
      setError(undefined);
    } catch (e) {
      if (!isClientClosed(e)) setError(describeError(e));
    } finally {
      setFetching(false);
    }
  };

  if (url) {
    return (
      <a href={url} target="_blank" rel="noopener">
        Open the ticket of {who}
      </a>
    );
  }
  return (
    <>
      <button type="button" className="link" onClick={() => void fetch()} disabled={fetching}>
        {fetching ? "Fetching…" : `Fetch the ticket of ${who}`}
      </button>
      {error && <span className="notice-error">{error}</span>}
    </>
  );
}
