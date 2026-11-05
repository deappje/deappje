import { type DependencyList, useCallback, useEffect, useRef, useState } from "react";
import { describeError, isClientClosed } from "../core";
import type { SyncState } from "../sync";

/** What a screen read from the core, and how to read it again. */
export interface Read<T> {
  /** Absent until the first read answers. */
  data: T | undefined;
  error: string | undefined;
  reload: () => Promise<void>;
}

/**
 * What a screen reads from the core: when it appears, after every sync and
 * after its own writes. An answer that a later read overtook, or that
 * comes back when the screen is gone, is dropped, and so is the refusal of
 * a client that was closed under the screen: a screen never shows what it
 * no longer asked for.
 */
export function useRead<T>(sync: SyncState, read: () => Promise<T>, deps: DependencyList): Read<T> {
  const [data, setData] = useState<T | undefined>();
  const [error, setError] = useState<string | undefined>();
  const latest = useRef(0);

  // eslint-disable-next-line react-hooks/exhaustive-deps -- `read` is the caller's closure over `deps`
  const reload = useCallback(async () => {
    const mine = ++latest.current;
    try {
      const answer = await read();
      if (latest.current !== mine) return;
      setData(answer);
      setError(undefined);
    } catch (e) {
      if (latest.current !== mine || isClientClosed(e)) return;
      setError(describeError(e));
    }
  }, deps);

  useEffect(() => {
    void reload();
    return () => {
      latest.current += 1;
    };
  }, [reload, sync.tick]);

  return { data, error, reload };
}

/** A screen's writes. */
export interface Write {
  busy: boolean;
  error: string | undefined;
  /**
   * Runs one write: the failure is shown, the screen is read again and a
   * sync is asked for. Answers whether it went through, so a form clears
   * only then.
   */
  run: (work: () => Promise<unknown>) => Promise<boolean>;
}

export function useWrite(sync: SyncState, reload: () => Promise<void>): Write {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | undefined>();
  const { syncNow } = sync;

  const run = useCallback(
    async (work: () => Promise<unknown>) => {
      setBusy(true);
      try {
        let failure: unknown;
        try {
          await work();
        } catch (e) {
          if (isClientClosed(e)) return false;
          failure = e;
        }
        setError(failure === undefined ? undefined : describeError(failure));
        // Read again either way: a write that failed half way still changed what it reached.
        await reload();
        // The write shows as pending at once; the sync that sends it need not hold the form.
        if (failure === undefined) void syncNow();
        return failure === undefined;
      } finally {
        setBusy(false);
      }
    },
    [reload, syncNow],
  );

  return { busy, error, run };
}
