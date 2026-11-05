import type { Client } from "../core";
import type { SyncState } from "../sync";
import { useRead, useWrite } from "./use";

/**
 * The key requests this browser may approve: another device of a member
 * (or of oneself) asking for a group's keys. An invite vouches for one;
 * otherwise the person compares the fingerprint the other device shows.
 */
export function Approvals({ client, sync }: { client: Client; sync: SyncState }) {
  const pending = useRead(sync, () => client.core.pendingKeyRequests(), [client]);
  const write = useWrite(sync, pending.reload);
  const error = write.error ?? pending.error;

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
    </>
  );
}
