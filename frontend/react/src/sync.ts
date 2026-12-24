import { useCallback, useEffect, useRef, useState } from "react";
import { type Client, describeError, type GoneGroup, isClientClosed, isUnreachable, type SyncReport } from "./core";
import { failureWords, groupNames, type Notice, supplyWanted, tell, unreachable } from "./report";

/** What the periodic sync tells the screens. */
export interface SyncState {
  /** Bumps after every sync: a screen re-reads the core on it. */
  tick: number;
  syncing: boolean;
  last: SyncReport | undefined;
  /** What the last sync could not do, in words; never that the server could not be reached, which is `offline`. */
  error: string | undefined;
  /**
   * The last sync could not reach the server, for all of it or a part: the
   * browser is offline, or the server or a part of it is down. Nothing was
   * decided, what is written waits, and the next sync tries again.
   */
  offline: boolean;
  /**
   * One sync now (after a write, after an approval), done when it resolves.
   * Asked for while another is in flight, it is the one that follows it:
   * the one in flight may have read the outbox before the caller's write.
   */
  syncNow: () => Promise<void>;
  /** What the syncs so far have to tell the person, until each is dismissed. */
  notices: Notice[];
  dismiss: (id: string) => void;
  /** The groups a sync found are not the person's any more and that are not forgotten yet. */
  gone: GoneGroup[];
  /** What was asked of the group's devices for a file the bucket let go, by object: put back, or not to be had. */
  answered: ReadonlyMap<string, boolean>;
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
  const [notices, setNotices] = useState<Notice[]>([]);
  const [answered, setAnswered] = useState<ReadonlyMap<string, boolean>>(new Map());
  const dismiss = useCallback((id: string) => setNotices((all) => all.filter((n) => n.id !== id)), []);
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
        const report = await client.core.sync();
        // What the report asks of a shell (report.ts): a file a holder is asked for, and what the person is to be told.
        await supplyWanted(client, report);
        const names = await groupNames(client, report);
        if (!shown()) return;
        setLast(report);
        const nameOf = (id: string) => names.get(id) ?? "a group";
        setError(failureWords(report, nameOf));
        setOffline(unreachable(report));
        const told = tell(report, nameOf, Date.now());
        if (told.length > 0) setNotices((all) => [...all, ...told]);
        if (report.files_answered.length > 0) setAnswered((all) => new Map([...all, ...report.files_answered.map((f) => [f.object_id, f.restored] as const)]));
      } catch (e) {
        if (isClientClosed(e) || !shown()) return;
        // No part of the server answered: that is being offline, not a failure.
        const offline = isUnreachable(e);
        setError(offline ? undefined : describeError(e));
        setOffline(offline);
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

  const gone = notices.flatMap((n) => (n.gone ? [n.gone] : []));
  return { tick, syncing, last, error, offline, syncNow, notices, dismiss, gone, answered };
}
