// How the browser's session reaches the core. The core keeps a session
// token and sends it as `x-session-token`; a browser signed in through
// Kratos's browser flow holds a cookie it cannot read instead. So the web
// shell gives the core this marker as its token: the core then asks whoami
// and sends the API calls as a signed-in device, and the transport drops
// the marker's header so the cookie is what authenticates.
export const SESSION_TOKEN_HEADER = "x-session-token";
export const COOKIE_SESSION = "cookie";

const REMEMBER = "deappje.remember";

/** Whether this browser was asked to keep its device key and store. */
export function isRemembered(store: Pick<Storage, "getItem"> = localStorage): boolean {
  try {
    return store.getItem(REMEMBER) === "1";
  } catch {
    return false;
  }
}

export function setRemembered(remember: boolean, store: Pick<Storage, "setItem" | "removeItem"> = localStorage): void {
  if (remember) store.setItem(REMEMBER, "1");
  else store.removeItem(REMEMBER);
}

/** Where "Sign in with Basable" goes: Kratos's browser flow, back to `returnTo` after. */
export function signInUrl(returnTo: string): string {
  return `/.ory/self-service/login/browser?return_to=${encodeURIComponent(returnTo)}`;
}

// Signing out. The session is Kratos's cookie, which the page cannot read
// or clear, and the core's own logout ends a session *token* (the web has
// none: its token is the marker above, which Kratos answers with 403). So
// the shell ends the cookie's session itself, in Kratos's two steps for a
// browser: the logout flow answers the session's logout token (401 when no
// session came with the request), and the logout, asked with that token,
// ends the session and clears the cookie (204 to a caller that accepts
// JSON). Going to the flow's address as a page, which is what the app did
// before, only shows that JSON: nothing is signed out by it.

/** Kratos's logout flow for a browser: `{ logout_url, logout_token }` for the cookie's session, 401 without one. */
export const LOGOUT_FLOW_URL = "/.ory/self-service/logout/browser";

/** Kratos's logout: with a flow's token, ends the cookie's session. */
export const LOGOUT_URL = "/.ory/self-service/logout";

/** `fetch` as the page has it; a test passes a model of Kratos. */
export type Http = typeof fetch;

const browserFetch: Http = (...args) => fetch(...args);

/** The cookie's session was not ended: whoever opens this browser is still signed in. `reason` is for the screen. */
export class SignOutFailed extends Error {
  readonly reason: string;

  constructor(reason: string) {
    super(`signing out did not work: ${reason}`);
    this.name = "SignOutFailed";
    this.reason = reason;
  }
}

const UNREACHABLE = "the sign-in service could not be reached";

async function ask(http: Http, url: string): Promise<Response> {
  try {
    // Never from a cache: a remembered answer would end nothing.
    return await http(url, { credentials: "include", cache: "no-store", headers: { Accept: "application/json" } });
  } catch {
    throw new SignOutFailed(UNREACHABLE);
  }
}

/**
 * The logout token of the cookie's session, `undefined` when the browser
 * holds no session (signed out already, or expired). Ends nothing yet: a
 * caller with something to do while still signed in does it between this
 * and `endSession`.
 */
export async function logoutToken(http: Http = browserFetch): Promise<string | undefined> {
  const response = await ask(http, LOGOUT_FLOW_URL);
  if (response.status === 401) return undefined;
  if (response.status !== 200) throw new SignOutFailed(`the sign-in service answered ${response.status}`);
  let flow: { logout_token?: unknown; logout_url?: unknown };
  try {
    flow = (await response.json()) as typeof flow;
  } catch {
    throw new SignOutFailed("the sign-in service answered something that is no logout flow");
  }
  // The token alone is used, on this origin: the flow's own address is
  // built from Kratos's configured base URL, and a page follows no address
  // a response names. `logout_url` is read only where the token is not
  // given beside it.
  if (typeof flow.logout_token === "string" && flow.logout_token !== "") return flow.logout_token;
  if (typeof flow.logout_url === "string") {
    try {
      const token = new URL(flow.logout_url, "https://kratos.invalid").searchParams.get("token");
      if (token) return token;
    } catch {
      // Falls through: no token.
    }
  }
  throw new SignOutFailed("the sign-in service answered a logout flow without a token");
}

/** Ends the cookie's session with its logout token. Resolves only when Kratos says it is over (or that there was none). */
export async function endSession(token: string, http: Http = browserFetch): Promise<void> {
  const response = await ask(http, `${LOGOUT_URL}?token=${encodeURIComponent(token)}`);
  // 204 is the logout; 401 is a session that ended in between.
  if (response.status === 204 || response.status === 401) return;
  throw new SignOutFailed(`the sign-in service answered ${response.status}`);
}

/** Ends the cookie's session, if there is one: both steps. */
export async function endBrowserSession(http: Http = browserFetch): Promise<void> {
  const token = await logoutToken(http);
  if (token !== undefined) await endSession(token, http);
}
