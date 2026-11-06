export type {
  Balance,
  CalendarEntry,
  CoreError,
  CurrencyBalances,
  DeviceView,
  ExpenseShare,
  ExportBundle,
  GoneGroup,
  GroupSection,
  GroupUnread,
  GroupView,
  Identity,
  Membership,
  NoteSession,
  ObjectBody,
  ObjectView,
  OptionTally,
  PairingError,
  PendingRequestView,
  PollTally,
  PoolBalances,
  ReactionCount,
  SyncReport,
  TimelineEntry,
  TimelineKind,
  Transfer,
} from "../wasm/deappje_core.js";
// The one derivation that needs no core: the shares of an expense that is still a form.
export { splitExpense } from "../wasm/deappje_core.js";
export { type Client, ClientClosed, isClientClosed, openClient } from "./client";
export { type CoreModule, loadCore } from "./load";
export { COOKIE_SESSION, isRemembered, setRemembered, SIGN_OUT_URL, signInUrl } from "./session";
export { hasWebCryptoX25519 } from "./seams/deviceKey";

/** The core's failure, if that is what was thrown. */
export function asCoreError(e: unknown): import("../wasm/deappje_core.js").CoreError | undefined {
  return e instanceof Error && "kind" in e ? (e as import("../wasm/deappje_core.js").CoreError) : undefined;
}

/** What to show for a failure. */
export function describeError(e: unknown): string {
  const core = asCoreError(e);
  if (core) return core.message;
  return e instanceof Error ? e.message : String(e);
}
