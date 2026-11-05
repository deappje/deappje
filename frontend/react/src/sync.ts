import { useCallback, useEffect, useRef, useState } from "react";
import { asCoreError, type Client, describeError, isClientClosed, type SyncReport } from "./core";

/** What the periodic sync tells the screens. */
export interface SyncState {
  /** Bumps after every sync: a screen re-reads the core on it. */
  tick: number;
  syncing: boolean;
  last: SyncReport | undefined;
  error: string | undefined;
  /** The last sync could not reach the server at all: the browser is offline, or the server is down. */
  offline: boolean;
  /**
   * One sync now (after a write, after an approval), done when it resolves.
   * Asked for while another is in flight, it is the one that follows it:
   * the one in flight may have read the outbox before the caller's write.
   */
  syncNow: () => Promise<void>;
  /**
   * Registers what must be written before every sync pulls (a note's
   * editing session ends before the device learns of other edits);
   * answers how to take the registration back.
   */
  beforeSync: (finish: () => Promise<void>) => () => void;
}

/**
 * Syncs on load, when the tab comes back into view or focus, and every 30
 * seconds while visible. The browser gets no push, so this is its whole
 * wake-up (core/AGENTS.md, "Wake-ups"); the core's lock serialises a sync
 * that overlaps a write, and one sync at a time keeps a slow one from
 * stacking. A client that was closed is left alone, and what a sync of it
 * still in flight answers is not shown.
 */
export function useSync(client: Client | undefined, enabled: boolean, periodMs = 30_000): SyncState {
  const [tick, setTick] = useState(0);
  const [syncing, setSyncing] = useState(false);
  const [last, setLast] = useState<SyncReport | undefined>();
  const [error, setError] = useState<string | undefined>();
  const [offline, setOffline] = useState(false);
  // The sync in flight, and the one asked for while it ran.
  const running = useRef<Promise<void> | undefined>(undefined);
  const next = useRef<Promise<void> | undefined>(undefined);
  const before = useRef(new Set<() => Promise<void>>());
  const beforeSync = useCallback((finish: () => Promise<void>) => {
    before.current.add(finish);
    return () => void before.current.delete(finish);
  }, []);
  // The client the hook serves now; undefined once the screen is gone.
  const current = useRef<Client | undefined>(undefined);
  useEffect(() => {
    current.current = enabled ? client : undefined;
    return () => {
      current.current = undefined;
    };
  }, [client, enabled]);

  const syncNow = useCallback((): Promise<void> => {
    if (!client || !enabled || client.closed) return Promise.resolve();
    if (running.current) {
      next.current ??= running.current.then(() => {
        next.current = undefined;
        return syncNow();
      });
      return next.current;
    }
    const shown = () => current.current === client && !client.closed;
    const run = (async () => {
      setSyncing(true);
      try {
        // A failure to finish is its screen's to show; the sync goes on.
        await Promise.all([...before.current].map((finish) => finish().catch(() => {})));
        const report = await client.core.sync();
        if (!shown()) return;
        setLast(report);
        setError(report.failed.length > 0 ? report.failed.join("; ") : undefined);
        setOffline(false);
      } catch (e) {
        if (isClientClosed(e) || !shown()) return;
        setError(describeError(e));
        const core = asCoreError(e);
        setOffline(core?.kind === "api" && core.code === "unavailable");
      } finally {
        running.current = undefined;
        if (shown()) {
          setSyncing(false);
          setTick((t) => t + 1);
        }
      }
    })();
    running.current = run;
    return run;
  }, [client, enabled]);

  useEffect(() => {
    if (!client || !enabled) return;
    void syncNow();
    const whenVisible = () => {
      if (document.visibilityState === "visible") void syncNow();
    };
    window.addEventListener("focus", whenVisible);
    document.addEventListener("visibilitychange", whenVisible);
    const timer = setInterval(whenVisible, periodMs);
    return () => {
      window.removeEventListener("focus", whenVisible);
      document.removeEventListener("visibilitychange", whenVisible);
      clearInterval(timer);
    };
  }, [client, enabled, periodMs, syncNow]);

  return { tick, syncing, last, error, offline, syncNow, beforeSync };
}
