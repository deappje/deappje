export type {
  ApprovalError,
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
  LiveLocation,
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
  SyncFailure,
  SyncReport,
  TimelineEntry,
  TimelineKind,
  Transfer,
} from "../wasm/deappje_core.js";
// The one derivation that needs no core: the shares of an expense that is still a form.
export { splitExpense } from "../wasm/deappje_core.js";
export { type Client, ClientClosed, forgetBrowser, isClientClosed, openClient } from "./client";
export { type CoreModule, loadCore } from "./load";
export { COOKIE_SESSION, endBrowserSession, endSession, type Http, isRemembered, LOGOUT_FLOW_URL, LOGOUT_URL, logoutToken, setRemembered, signInUrl, SignOutFailed } from "./session";
export { hasWebCryptoX25519 } from "./seams/deviceKey";

/** The core's failure, if that is what was thrown. */
export function asCoreError(e: unknown): import("../wasm/deappje_core.js").CoreError | undefined {
  return e instanceof Error && "kind" in e ? (e as import("../wasm/deappje_core.js").CoreError) : undefined;
}

/** Whether a failure is the server not answering at all (the network, or a proxy with nobody behind it): nothing was decided. */
export function isUnreachable(e: unknown): boolean {
  const core = asCoreError(e);
  return core?.kind === "api" && core.code === "unavailable";
}

/** What `describeError` says of an edit of an object a newer version of the app wrote, which this one would rewrite without what it does not know. */
export const NEWER_OBJECT = "This was changed in a newer version of deappje. Update the app to edit it: in a browser, reloading the page does that.";

/** What to show for a failure: the core's words, but in plain words where the core's are a code. */
export function describeError(e: unknown): string {
  const core = asCoreError(e);
  if (core?.kind === "newer_object") return NEWER_OBJECT;
  if (core) return core.message;
  return e instanceof Error ? e.message : String(e);
}
