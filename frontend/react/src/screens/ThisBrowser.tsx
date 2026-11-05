import { useState } from "react";
import { type Client, hasWebCryptoX25519, type Identity } from "../core";
import { isQuality, QUALITIES } from "../media/image";
import { Qr } from "../media/Qr";
import { deviceQuality, setDeviceQuality } from "../media/quality";
import type { SyncState } from "../sync";
import { useRead } from "./use";

/**
 * The device this browser is: its fingerprint, large and as a QR, for a
 * device that approves it to read off the screen; how its key and store
 * are kept; its upload quality; signing out.
 */
export function ThisBrowser({ client, identity, remember, onRemember, onSignOut, sync }: { client: Client; identity: Identity; remember: boolean; onRemember: (remember: boolean) => void; onSignOut: () => void; sync: SyncState }) {
  const device = useRead(
    sync,
    async () => {
      const [fingerprint, deviceId, webCrypto] = await Promise.all([client.core.fingerprint(), client.core.deviceId(), hasWebCryptoX25519()]);
      return { fingerprint, deviceId, webCrypto };
    },
    [client],
  );
  const { fingerprint = "", deviceId = "", webCrypto } = device.data ?? {};
  const [quality, setQuality] = useState(deviceQuality);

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
      {/* What the code says is what the page shows: the fingerprint. What a pairing code says beyond it is the core's. */}
      {fingerprint && <Qr text={fingerprint} label="QR code of this browser's fingerprint" />}
      <dl className="facts">
        <dt>Signed in as</dt>
        <dd>{identity.email ?? identity.id}</dd>
        <dt>Device id</dt>
        <dd>
          <code>{deviceId}</code>
        </dd>
        <dt>Device key</dt>
        <dd>
          X25519 in software, {client.deviceKey === "software-indexeddb" ? "kept in this browser's storage" : "in memory for this tab"}.{" "}
          {webCrypto === true && "This browser could hold it as a non-extractable WebCrypto key; the core's key seam has to become asynchronous first."}
          {webCrypto === false && "This browser has no WebCrypto X25519."}
        </dd>
        <dt>Local store</dt>
        <dd>{client.storage === "indexeddb" ? "IndexedDB, read into memory at start, written through." : "Memory: gone when the tab closes."}</dd>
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
      <p className="notice">A photo is resized to this before it is encrypted, in every group that has no quality of its own.</p>
      <label className="check">
        <input type="checkbox" checked={remember} onChange={(e) => onRemember(e.target.checked)} />
        Remember this browser
      </label>
      <p className="notice">Changing it opens the core again with another key, so the groups see a new device that asks for keys once more.</p>
      <p>
        <button type="button" onClick={onSignOut}>
          Sign out
        </button>
      </p>
    </>
  );
}
