import { useState } from "react";
import { type Client, describeError, hasWebCryptoX25519, type Identity, isClientClosed } from "../core";
import { useDownload } from "../media/platform";
import { exported } from "./Notices";
import { isQuality, QUALITIES, QUALITY_NOTE } from "../media/image";
import { Qr } from "../media/Qr";
import { deviceQuality, setDeviceQuality } from "../media/quality";
import type { SyncState } from "../sync";
import { useRead } from "./use";

/**
 * The device this browser is: its fingerprint, large, for someone who
 * approves it to compare; its pairing code, as a QR for a phone to scan
 * and as text to paste where there is no camera; how its key and store
 * are kept, and forgetting them; its upload quality; signing out.
 */
export function ThisBrowser({ client, identity, remember, onRemember, onSignOut, onSignedOut, sync }: { client: Client; identity: Identity; remember: boolean; onRemember: (remember: boolean) => void; onSignOut: (forget?: boolean) => void; onSignedOut: () => void; sync: SyncState }) {
  const device = useRead(
    sync,
    async () => {
      const [fingerprint, deviceId, pairing, webCrypto] = await Promise.all([client.core.fingerprint(), client.core.deviceId(), client.core.pairingCode(), hasWebCryptoX25519()]);
      return { fingerprint, deviceId, pairing, webCrypto };
    },
    [client],
  );
  const { fingerprint = "", deviceId = "", pairing = "", webCrypto } = device.data ?? {};
  const [quality, setQuality] = useState(deviceQuality);
  const [copied, setCopied] = useState(false);
  const [problem, setProblem] = useState<string | undefined>();
  const [asking, setAsking] = useState(false);
  const download = useDownload();

  const deleteAccount = async () => {
    try {
      // The core forgets every group and key on this browser and is signed out with it.
      await client.core.deleteAccount();
      onSignedOut();
    } catch (e) {
      if (!isClientClosed(e)) setProblem(describeError(e));
    }
  };

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(pairing);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  };

  const chooseQuality = (value: string) => {
    if (!isQuality(value)) return;
    setDeviceQuality(value);
    setQuality(value);
  };

  return (
    <>
      <h1>This browser</h1>
      {device.error && <p className="notice-error">{device.error}</p>}
      <p className="notice">Another device approving this one compares this fingerprint with what it is shown.</p>
      <p className="fingerprint-large">{fingerprint || "…"}</p>
      {/* What the code says is the core's: this device's id and the hash of its public key. */}
      {pairing && (
        <>
          <Qr text={pairing} label="QR code for pairing this browser" />
          <p className="pairing">
            <code>{pairing}</code>
          </p>
          <p className="actions">
            {typeof navigator.clipboard?.writeText === "function" && (
              <button type="button" onClick={() => void copy()}>
                Copy the code
              </button>
            )}
            <span className="meta" role="status">
              {copied ? "Copied." : ""}
            </span>
          </p>
          <p className="notice">A device of yours that holds your groups scans this code, or you paste it on that device's Approvals page: it then approves this browser for every group it holds, once this browser has asked (it asks at its first sync).</p>
        </>
      )}
      <dl className="facts">
        <dt>Signed in as</dt>
        <dd>{identity.email ?? identity.id}</dd>
        <dt>Device id</dt>
        <dd>
          <code>{deviceId}</code>
        </dd>
        <dt>Device key</dt>
        <dd>
          X25519 in software, {client.deviceKey === "software-indexeddb" ? "kept in this browser's storage, sealed with a key the browser does not give out" : "in memory for this tab"}.{" "}
          {webCrypto === true && "This browser could hold it as a non-extractable WebCrypto key; the core's key seam has to become asynchronous first."}
          {webCrypto === false && "This browser has no WebCrypto X25519."}
        </dd>
        <dt>Local store</dt>
        <dd>{client.storage === "indexeddb" ? "IndexedDB, every row sealed with the same key, read into memory at start, written through." : "Memory: gone when the tab closes."}</dd>
      </dl>
      <label className="quality">
        Upload quality
        <select value={quality} onChange={(e) => chooseQuality(e.target.value)}>
          {Object.entries(QUALITIES).map(([key, q]) => (
            <option key={key} value={key}>
              {q.label}
            </option>
          ))}
        </select>
      </label>
      <p className="notice">For the photos you add in every group that has no quality of its own. {QUALITY_NOTE}</p>
      <p>
        <button type="button" onClick={() => void exported(client).then(download, (e: unknown) => !isClientClosed(e) && setProblem(describeError(e)))}>
          Export everything
        </button>
      </p>
      <p className="notice">Every group this browser holds a key of, in one ZIP archive to read without the app. The server keeps nothing for long: this is the backup.</p>
      {problem && <p className="notice-error">{problem}</p>}
      <label className="check">
        <input type="checkbox" checked={remember} onChange={(e) => onRemember(e.target.checked)} />
        Remember this browser
      </label>
      {remember ? (
        <p className="notice">
          Unticking it makes this browser forget: its device key and its copy of your groups are erased here and it is taken out of your devices. It goes on as a new device, for this tab only, that asks for keys once more. What you wrote here that was not sent yet is sent first if the server can be reached, and lost if not.
        </p>
      ) : (
        <p className="notice">Ticking it keeps a device key and a copy of your groups in this browser, for whoever uses this browser profile to open. It starts as a new device that asks for keys once more; the device this tab was is taken out of your devices.</p>
      )}
      <p className="actions">
        <button type="button" onClick={() => onSignOut()}>
          Sign out
        </button>
        {remember && (
          <button type="button" onClick={() => onSignOut(true)}>
            Sign out and forget this browser
          </button>
        )}
      </p>
      {remember ? (
        <p className="notice">This browser is remembered: signing out keeps its device key and its copy of your groups here for the next sign-in. On a computer that is not yours alone, sign out and forget: both are erased and this browser is taken out of your devices.</p>
      ) : (
        <p className="notice">This browser is not remembered: signing out takes it out of your devices, and the next sign-in is a new device.</p>
      )}
      <h2>Delete my account</h2>
      {asking ? (
        <>
          <p role="alert">
            This deletes your account for good. You leave every group: a group you are alone in is deleted with everything in it, and one you were the only admin of gets its earliest member as admin. What you wrote stays with the others as they hold it. This browser forgets every group and key and is signed out, and your other devices can no longer sync. It cannot be undone.
          </p>
          <p className="actions">
            <button type="button" onClick={() => void deleteAccount()}>
              Delete my account for good
            </button>
            <button type="button" className="link" onClick={() => setAsking(false)}>
              Keep my account
            </button>
          </p>
        </>
      ) : (
        <p>
          <button type="button" className="link" onClick={() => setAsking(true)}>
            Delete my account
          </button>
        </p>
      )}
    </>
  );
}
