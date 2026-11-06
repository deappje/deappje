import { useState } from "react";
import { type Client, describeError, isClientClosed } from "../core";
import { useDownload } from "../media/platform";
import type { SyncState } from "../sync";

/**
 * What the syncs had to tell: a group that is gone, messages a group no
 * longer keeps, a write the server did not take, with the person's words.
 * Each stays until it is dismissed. A group that is gone is still on this
 * browser: it can be exported, and it is forgotten when the person says.
 */
export function Notices({ client, sync }: { client: Client; sync: SyncState }) {
  const download = useDownload();
  const [problem, setProblem] = useState<string | undefined>();
  const [busy, setBusy] = useState(false);
  if (sync.notices.length === 0) return null;

  const act = async (work: () => Promise<void>) => {
    setBusy(true);
    try {
      await work();
      setProblem(undefined);
    } catch (e) {
      if (!isClientClosed(e)) setProblem(describeError(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="notices" aria-label="Notices">
      {problem && <p className="notice-error">{problem}</p>}
      <ul>
        {sync.notices.map((n) => (
          <li key={n.id} role="status">
            <span>{n.text}</span>
            <span className="actions">
              {n.gone && (
                <>
                  <button type="button" className="link" disabled={busy} onClick={() => void act(async () => download(await exported(client, n.gone!.group_id)))}>
                    Export it
                  </button>
                  <button
                    type="button"
                    className="link"
                    disabled={busy}
                    onClick={() =>
                      void act(async () => {
                        await client.core.forgetGroup(n.gone!.group_id);
                        sync.dismiss(n.id);
                      })
                    }
                  >
                    Forget it
                  </button>
                </>
              )}
              {!n.gone && (
                <button type="button" className="link" onClick={() => sync.dismiss(n.id)}>
                  Dismiss
                </button>
              )}
            </span>
          </li>
        ))}
      </ul>
    </section>
  );
}

/** The core's export of a group, as a file to hand over: its name, its type and its bytes, as they are. */
export async function exported(client: Client, groupId?: string) {
  const bundle = await (groupId ? client.core.exportGroup(groupId) : client.core.exportAll());
  return { name: bundle.file_name, type: bundle.mime_type, content: bundle.bytes };
}
