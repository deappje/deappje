import { type FormEvent, useState } from "react";
import { type Client, describeError, isClientClosed, type PairingError, type PendingRequestView } from "../core";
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

/**
 * The key requests this browser may approve: another device of a member
 * (or of oneself) asking for a group's keys. An invite vouches for one;
 * otherwise the person compares the fingerprint the other device shows,
 * or pastes that device's pairing code: the core then checks the key
 * against the code and approves every request of the device at once. A
 * phone scans the code; a browser has no camera to rely on and takes it
 * as text.
 */
export function Approvals({ client, sync }: { client: Client; sync: SyncState }) {
  const pending = useRead(sync, () => client.core.pendingKeyRequests(), [client]);
  const write = useWrite(sync, pending.reload);
  const [code, setCode] = useState("");
  const [paired, setPaired] = useState<PendingRequestView[] | undefined>();
  const [refusal, setRefusal] = useState<string | undefined>();
  const [pairing, setPairing] = useState(false);
  const error = write.error ?? pending.error;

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
                  {r.invite_verified === false && "Its invite tag does not match: approve only after comparing the fingerprint."}
                  {r.invite_verified === undefined && "No invite: compare the fingerprint with what the device shows."}
                </span>
              </div>
              <button type="button" onClick={() => void write.run(() => client.core.approveKeyRequest(r.request_id))} disabled={write.busy}>
                Approve
              </button>
            </li>
          ))}
        </ul>
      )}
      <form className="fields" onSubmit={pair} aria-label="Approve a device by its pairing code">
        <h2>By pairing code</h2>
        <p className="meta">A device of yours shows its pairing code on its own page. Pasted here, it approves that device for every group this browser holds, without comparing fingerprints by eye.</p>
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
