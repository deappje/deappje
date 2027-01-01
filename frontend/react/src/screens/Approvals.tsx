import { type FormEvent, useState } from "react";
import { type ApprovalError, type Client, describeError, isClientClosed, type PairingError, type PendingRequestView } from "../core";
import type { SyncState } from "../sync";
import { useRead, useWrite } from "./use";

/** How a pasted pairing code was refused, in words. */
export function pairingRefusal(e: unknown): string {
  const refusal = e instanceof Error && e.name === "PairingError" ? (e as PairingError) : undefined;
  switch (refusal?.kind) {
    case "not_a_code":
      return "That is no pairing code. A code starts with deappje://pair/ and stands on the device's own page, under its QR.";
    case "no_request":
      return "That device has not asked for keys. It asks at its first sync: open the app on it, wait a moment, and try again.";
    case "mismatch":
      return `The server offers another key for that device than the one its code was made from: the code says ${refusal.shown}, the server ${refusal.offered}. Nothing was approved.`;
    default:
      return describeError(e);
  }
}

/** How a tap on Approve was refused, in words. */
export function approvalRefusal(e: unknown): string {
  const refusal = e instanceof Error && e.name === "ApprovalError" ? (e as ApprovalError) : undefined;
  switch (refusal?.kind) {
    case "gone":
      return "That request is no longer open: another device answered it, or its device is gone.";
    case "changed":
      return `Not approved. The server now offers another device or key under that request than this page showed: it showed ${refusal.shown}, the server offers ${refusal.offered}. Read the list again, and approve nothing whose code keeps changing.`;
    case "needs_pairing":
      return "Nothing is shared with that device that its keys could be sealed under. Paste its pairing code below, or send it an invite link.";
    default:
      return describeError(e);
  }
}

/**
 * The key requests this browser may approve: another device of a member
 * (or of oneself) asking for a group's keys. A tap approves one the
 * invite vouches for (its keys go out sealed under the link's secret),
 * and a subgroup's from a device that holds the parent's key. Any other
 * has nothing a tap could seal its keys under: the person pastes that
 * device's pairing code, which carries a secret of its own; the core
 * checks the device's key against the code and approves every request
 * of the device at once. A phone scans the code; a browser has no camera
 * to rely on and takes it as text.
 */
export function Approvals({ client, sync }: { client: Client; sync: SyncState }) {
  const pending = useRead(sync, () => client.core.pendingKeyRequests(), [client]);
  const write = useWrite(sync, pending.reload);
  const [code, setCode] = useState("");
  const [paired, setPaired] = useState<PendingRequestView[] | undefined>();
  const [refusal, setRefusal] = useState<string | undefined>();
  const [pairing, setPairing] = useState(false);
  const [denied, setDenied] = useState<string | undefined>();
  const error = denied ?? write.error ?? pending.error;

  // What is approved is what this page showed: the core is handed the device, its fingerprint and the
  // invite's verdict back, and refuses when the server has put anything else under the request since.
  const approve = (r: PendingRequestView) =>
    void write.run(async () => {
      setDenied(undefined);
      try {
        await client.core.approveKeyRequest(r.request_id, r.device_id, r.fingerprint, r.invite_verified);
      } catch (e) {
        if (isClientClosed(e) || !(e instanceof Error && e.name === "ApprovalError")) throw e;
        setDenied(approvalRefusal(e));
      }
    });

  const pair = async (e: FormEvent) => {
    e.preventDefault();
    if (!code.trim()) return;
    setPairing(true);
    try {
      const approved = await client.core.approvePairing(code.trim());
      setPaired(approved);
      setRefusal(undefined);
      setCode("");
      await pending.reload();
    } catch (e) {
      if (isClientClosed(e)) return;
      setPaired(undefined);
      setRefusal(pairingRefusal(e));
    } finally {
      setPairing(false);
    }
  };

  return (
    <>
      <h1>Approvals</h1>
      {error && <p className="notice-error">{error}</p>}
      {pending.data === undefined ? (
        <p className="notice">Loading…</p>
      ) : pending.data.length === 0 ? (
        <p className="notice">No device is waiting for keys.</p>
      ) : (
        <ul className="list">
          {pending.data.map((r) => (
            <li key={r.request_id} className="request">
              <div>
                <strong>{r.platform}</strong> device of {r.user_id}
                <br />
                <code className="fingerprint">{r.fingerprint}</code>
                <br />
                <span className="meta">
                  {r.invite_verified === true && "The invite link vouches for this device."}
                  {r.invite_verified !== true && !r.needs_pairing && "A device in the parent group: compare the fingerprint with what it shows. Only a device that holds the parent's key can open what you approve."}
                  {r.invite_verified === false && r.needs_pairing && "Its invite tag does not match: paste its pairing code below, after comparing the fingerprint."}
                  {r.invite_verified === undefined && r.needs_pairing && "No invite vouches for it: paste its pairing code below."}
                </span>
              </div>
              {!r.needs_pairing && (
                <button type="button" onClick={() => approve(r)} disabled={write.busy}>
                  Approve
                </button>
              )}
            </li>
          ))}
        </ul>
      )}
      <form className="fields" onSubmit={pair} aria-label="Approve a device by its pairing code">
        <h2>By pairing code</h2>
        <p className="meta">
          A device shows its pairing code on its own page. Pasted here, it approves that device for every group this browser holds. The code carries a secret of that device: pass it along only where nobody else reads
          it.
        </p>
        <label>
          The device's pairing code
          <input value={code} onChange={(e) => setCode(e.target.value)} placeholder="deappje://pair/…" disabled={pairing} />
        </label>
        {refusal && (
          <p className="notice-error" role="alert">
            {refusal}
          </p>
        )}
        {paired && (
          <p role="status">
            Approved: the {paired[0]?.platform} device <code className="fingerprint">{paired[0]?.fingerprint}</code>, for {paired.length === 1 ? "one group" : `${paired.length} groups`}.
          </p>
        )}
        <span className="actions">
          <button type="submit" disabled={pairing || !code.trim()}>
            Approve the device
          </button>
        </span>
      </form>
    </>
  );
}
