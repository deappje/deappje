import { type Client, hasWebCryptoX25519, type Identity, SIGN_OUT_URL } from "../core";
import type { SyncState } from "../sync";
import { useRead } from "./use";

/**
 * The device this browser is: its fingerprint large, for a phone to read
 * off the screen at an approval, and how its key and store are kept.
 */
export function ThisBrowser({ client, identity, remember, onRemember, sync }: { client: Client; identity: Identity; remember: boolean; onRemember: (remember: boolean) => void; sync: SyncState }) {
  const device = useRead(
    sync,
    async () => {
      const [fingerprint, deviceId, webCrypto] = await Promise.all([client.core.fingerprint(), client.core.deviceId(), hasWebCryptoX25519()]);
      return { fingerprint, deviceId, webCrypto };
    },
    [client],
  );
  const { fingerprint = "", deviceId = "", webCrypto } = device.data ?? {};
  const error = device.error;

  const signOut = async () => {
    try {
      await client.core.logout();
    } finally {
      window.location.assign(SIGN_OUT_URL);
    }
  };

  return (
    <>
      <h1>This browser</h1>
      {error && <p className="notice-error">{error}</p>}
      <p className="notice">Another device approving this one compares this fingerprint with what it is shown.</p>
      <p className="fingerprint-large">{fingerprint || "…"}</p>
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
      <label className="check">
        <input type="checkbox" checked={remember} onChange={(e) => onRemember(e.target.checked)} />
        Remember this browser
      </label>
      <p className="notice">Changing it opens the core again with another key, so the groups see a new device that asks for keys once more.</p>
      <p>
        <button type="button" onClick={signOut}>
          Sign out
        </button>
      </p>
    </>
  );
}
