import { useEffect, useRef, useState } from "react";
import { Auth } from "./Auth";
import { type Client, COOKIE_SESSION, type CoreModule, describeError, endSession, forgetBrowser, type Http, type Identity, isRemembered, isUnreachable, logoutToken, openClient, setRemembered, SignOutFailed } from "./core";
import { useLinkClick, useLocation, navigate } from "./router";
import { Approvals } from "./screens/Approvals";
import { Groups } from "./screens/Groups";
import { Join } from "./screens/Join";
import { Notices } from "./screens/Notices";
import { SignIn } from "./screens/SignIn";
import { Group } from "./screens/group/Group";
import { ThisBrowser } from "./screens/ThisBrowser";
import { type SyncState, useSync } from "./sync";

/** The core, opened, and who it is signed in as (nobody: the sign-in screen). */
export interface Session {
  client: Client;
  identity: Identity | undefined;
  /** False when the server could not be reached and this is who the device remembers; the app then shows what it holds. */
  fresh?: boolean;
}

/**
 * Who a client is signed in as, as far as the device knows
 * (`knownSession`): the server's answer when it gives one, and without a
 * network who last signed in here, so the app opens on what the browser
 * holds. A browser the server knows registers itself as a `web` device (a
 * repeat refreshes); without the server it is the device it was.
 */
export async function sessionOf(client: Client): Promise<Session> {
  const known = await client.core.knownSession();
  if (known?.fresh) await client.core.registerDevice("web");
  return { client, identity: known?.identity, fresh: known?.fresh ?? true };
}

const PENDING_JOIN = "deappje.pending-join";

/**
 * Opens the core as this browser and asks who the cookie signs in as. The
 * browser's session is a cookie the core cannot read, so the core gets the
 * marker and its transport sends the cookie (core/session.ts).
 */
async function openBrowser(module: CoreModule, remember: boolean): Promise<Session> {
  const client = await openClient(module, { remember, origin: window.location.origin });
  try {
    await client.core.setSessionToken(COOKIE_SESSION);
    return await sessionOf(client);
  } catch (e) {
    // Nobody holds this client: a retry opens another over the same store.
    client.dispose();
    throw e;
  }
}

/** What the screen says when the cookie's session could not be ended: nobody is shown as signed out while they are not. */
export function stillSignedIn(e: unknown): string {
  const reason = e instanceof SignOutFailed ? e.reason : describeError(e);
  return `Signing out did not work: ${reason}. You are still signed in here, and so is anyone who opens this browser. Try again.`;
}

/** The same for an account that is deleted already: the session that is left ends with the account. */
export function sessionLeft(e: unknown): string {
  const reason = e instanceof SignOutFailed ? e.reason : describeError(e);
  return `Your account is deleted, but this browser's session could not be ended: ${reason}. It ends when the deletion is done; until then, close this browser or try again from the sign-in it shows.`;
}

/** What a browser that was made to forget says, by whether it could take itself out of the person's devices. */
export const FORGOTTEN = {
  removed: "This browser has forgotten its device key and its copy of your groups, and is no longer one of your devices. It is a new device now, for this tab only, and asks for keys once more.",
  listed: "This browser has forgotten its device key and its copy of your groups, but it could not be taken out of your devices: the server could not be reached. Take it out from another device, on a group's Members page. Here it is a new device now, for this tab only.",
  signedOut: "This browser has forgotten its device key and its copy of your groups. If it was one of your devices it is still listed as one, since nobody is signed in here to take it out: do that from another device, on a group's Members page.",
};

/** What a browser that is remembered from now on says. */
export const REMEMBERED = "This browser is remembered from now on: it keeps a device key and a copy of your groups here, as a new device that asks for keys once more.";

/** What the screen says when what the browser kept could not be erased. */
export function notErased(e: unknown): string {
  return `This browser's device key and its copy of your groups could not be erased: ${describeError(e)}. Clear this site's data in the browser's settings to be rid of them.`;
}

/** Closes a remembered client and erases what it kept, once its last write has landed and its database is closed. */
async function forgetKept(client: Client): Promise<void> {
  client.dispose();
  await client.freed();
  await forgetBrowser();
}

/**
 * The app. `open` is how the core is opened, `leave` how the page goes to
 * another one and `http` how Kratos is asked to end the cookie's session,
 * which the core cannot: this browser's own unless a test stands in for
 * the server, for the navigation jsdom does not do and for Kratos.
 */
export function App({ module, open = openBrowser, leave = (url) => window.location.assign(url), http }: { module: CoreModule; open?: (module: CoreModule, remember: boolean) => Promise<Session>; leave?: (url: string) => void; http?: Http }) {
  const [remember, setRemember] = useState(isRemembered);
  const [session, setSession] = useState<Session | undefined>();
  const [failure, setFailure] = useState<unknown>();
  // What signing out or forgetting could not do, said where the person is: still signed in, or signed out with something left.
  const [signOutProblem, setSignOutProblem] = useState<string | undefined>();
  // What "Remember this browser" did when it was changed.
  const [told, setTold] = useState<string | undefined>();
  // One thing at a time: a sign-out, or a change of "Remember this browser".
  const working = useRef(false);
  // Bumped by "Try again": the core is opened once more.
  const [attempt, setAttempt] = useState(0);
  const location = useLocation();
  const onLink = useLinkClick();

  useEffect(() => {
    let cancelled = false;
    let opened: Client | undefined;
    setSession(undefined);
    setFailure(undefined);
    open(module, remember).then(
      (s) => {
        if (cancelled) {
          s.client.dispose();
          return;
        }
        opened = s.client;
        setSession(s);
        // A join link opened while signed out continues after the sign-in.
        const pending = sessionStorage.getItem(PENDING_JOIN);
        if (s.identity && pending) {
          sessionStorage.removeItem(PENDING_JOIN);
          navigate(pending, true);
        }
      },
      (e: unknown) => !cancelled && setFailure(e ?? "The app did not open."),
    );
    return () => {
      cancelled = true;
      opened?.dispose();
    };
  }, [module, remember, open, attempt]);

  const signedIn = session?.identity !== undefined;
  const sync = useSync(session?.client, signedIn);
  // A join link opened while signed out is kept for after the sign-in.
  const joining = location.pathname.startsWith("/join/");
  useEffect(() => {
    if (session && !session.identity && joining) sessionStorage.setItem(PENDING_JOIN, location.pathname + location.hash);
  }, [session, joining, location]);

  // Opened without the server: once a sync gets through, the server is asked who is signed in, and the browser registers.
  const stale = session?.identity !== undefined && session.fresh === false;
  const reachable = sync.tick > 0 && !sync.offline;
  useEffect(() => {
    if (!session || !stale || !reachable) return;
    let gone = false;
    sessionOf(session.client).then(
      (now) => !gone && setSession(now),
      () => {},
    );
    return () => {
      gone = true;
    };
  }, [session, stale, reachable]);

  /**
   * "Remember this browser", changed: the core is opened again, as another
   * device. The device this browser was takes itself out of the person's
   * devices first, after a last sync for what it had not sent yet, while
   * it is signed in. Turned off, what it kept is erased: the device
   * secret, the store with every group key, the core's secrets
   * (`forgetBrowser`). Nobody signed in, it erases all the same and says
   * that the device may still be listed.
   */
  const chooseRemember = async (value: boolean) => {
    if (!session || value === remember || working.current) return;
    working.current = true;
    setSignOutProblem(undefined);
    setTold(undefined);
    const { client, identity } = session;
    try {
      let removed = false;
      if (identity) {
        try {
          await client.core.sync().catch(() => {});
          await client.core.removeDevice(await client.core.deviceId());
          removed = true;
        } catch {
          // Not reachable: the device stays listed, and the person is told.
        }
      }
      if (value) {
        if (identity) setTold(REMEMBERED);
      } else {
        setSession(undefined);
        try {
          await forgetKept(client);
          setTold(!identity ? FORGOTTEN.signedOut : removed ? FORGOTTEN.removed : FORGOTTEN.listed);
        } catch (e) {
          setSignOutProblem(notErased(e));
        }
      }
      setRemembered(value);
      setRemember(value);
    } finally {
      working.current = false;
    }
  };

  /**
   * Signs out. The browser's session is Kratos's cookie, so Kratos ends
   * it, in its two steps (core/session.ts), and only when it has does the
   * core forget who was signed in and the sign-in screen show: a person
   * who looks signed out is signed out. When Kratos cannot be asked, or
   * refuses, nothing changes but a line that says so.
   *
   * A remembered browser keeps its key and its copy for the next sign-in,
   * unless it is told to `forget`: then it takes itself out of the
   * person's devices, as a browser that is not remembered does, and
   * erases what it kept once the session is over.
   */
  const signOut = async (forget = false) => {
    if (!session || working.current) return;
    working.current = true;
    setSignOutProblem(undefined);
    setTold(undefined);
    const { client } = session;
    const { core } = client;
    const erase = forget && client.remember;
    try {
      try {
        // First whether there is a session to end, and its token: nothing is undone if Kratos is out of reach.
        const token = await logoutToken(http);
        try {
          // A browser that is not remembered is a device for this one session: signed out, it is no
          // device of the person's any more, so the server forgets it and it forgets what it held.
          // While the session still lives: the server takes a device out for its owner only.
          // A browser told to forget goes the same way, after a last sync for what it had not sent.
          if (erase) await core.sync().catch(() => {});
          if (!client.remember || erase) await core.removeDevice(await core.deviceId());
        } catch {
          // Not reachable: the device stays listed until it is taken out from another one.
        }
        if (token !== undefined) await endSession(token, http);
      } catch (e) {
        setSignOutProblem(stillSignedIn(e));
        return;
      }
      try {
        // The core's own: the identity it remembered and the shares it ran. Its word to Kratos is
        // for a session token, which a browser has none of.
        await core.logout();
      } catch {
        // Signed out either way: the cookie's session is over.
      }
      if (erase && !(await forgotten(client))) return;
      showSignIn();
    } finally {
      working.current = false;
    }
  };

  /**
   * A signed-out browser erases what it kept. True when it is gone: the
   * page that is loaded next finds nothing and is not remembered. When it
   * could not be erased the sign-in screen stays, not loaded again, with
   * what is left and how to be rid of it.
   */
  const forgotten = async (client: Client): Promise<boolean> => {
    try {
      await forgetKept(client);
      return true;
    } catch (e) {
      setSession({ client, identity: undefined });
      navigate("/", true);
      setSignOutProblem(notErased(e));
      return false;
    }
  };

  /** The sign-in screen at once, and the page loaded again from the start: nothing of the session stays in the tab's memory. */
  const showSignIn = () => {
    if (!session) return;
    setSession({ client: session.client, identity: undefined });
    navigate("/", true);
    leave("/");
  };

  /**
   * The core signed itself out already (the account was deleted): the
   * cookie's session is ended too. It dies with the account in any case,
   * so a failure here is said on the sign-in screen, which stays. There
   * is nobody left to remember this browser for: what it kept is erased.
   */
  const signedOut = async () => {
    if (!session) return;
    if (session.client.remember && !(await forgotten(session.client))) return;
    try {
      const token = await logoutToken(http);
      if (token !== undefined) await endSession(token, http);
    } catch (e) {
      setSession({ client: session.client, identity: undefined });
      navigate("/", true);
      setSignOutProblem(sessionLeft(e));
      return;
    }
    showSignIn();
  };

  if (location.pathname.startsWith("/auth/")) {
    return (
      <Shell signedIn={false} onLink={onLink}>
        <Auth />
      </Shell>
    );
  }
  if (failure !== undefined) {
    // Nobody answered for the sign-in (the network, or the service behind the proxy): no login failed, so none is said to.
    const unreachable = isUnreachable(failure);
    return (
      <Shell signedIn={false} onLink={onLink}>
        <h1>deappje</h1>
        <p className="notice-error" role="alert">
          {unreachable ? "The sign-in service cannot be reached, so this browser cannot tell who is signed in. Check the connection and try again." : describeError(failure)}
        </p>
        {unreachable && (
          <p>
            <button type="button" onClick={() => setAttempt((n) => n + 1)}>
              Try again
            </button>
          </p>
        )}
      </Shell>
    );
  }
  if (!session) {
    return (
      <Shell signedIn={false} onLink={onLink}>
        <p className="notice">Opening…</p>
      </Shell>
    );
  }
  if (!session.identity) {
    return (
      <Shell signedIn={false} onLink={onLink}>
        {signOutProblem && (
          <p className="notice-error" role="alert">
            {signOutProblem}
          </p>
        )}
        {told && (
          <p className="notice" role="status">
            {told}
          </p>
        )}
        <SignIn remember={remember} onRemember={(value) => void chooseRemember(value)} returnTo={joining ? window.location.origin + "/" : window.location.href} joining={joining} />
      </Shell>
    );
  }

  return (
    <Shell signedIn onLink={onLink} syncing={sync.syncing} syncError={sync.error} offline={sync.offline} notices={<Notices client={session.client} sync={sync} />}>
      {stale && <p className="notice">The server could not be reached. This is what the browser held when it last could; what you write is sent when it can be.</p>}
      {signOutProblem && (
        <p className="notice-error" role="alert">
          {signOutProblem}
        </p>
      )}
      {told && (
        <p className="notice" role="status">
          {told}
        </p>
      )}
      <Screens client={session.client} identity={session.identity} sync={sync} remember={remember} onRemember={(value) => void chooseRemember(value)} onSignOut={(forget) => void signOut(forget)} onSignedOut={() => void signedOut()} />
    </Shell>
  );
}

const GROUP_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/**
 * The signed-in app: the screen the path names. `/g/<id>/…` is a group
 * and whatever of it follows, `/join/<code>#<secret>` an invite link
 * opened here; anything else is the list of groups.
 */
export function Screens({ client, identity, sync, remember, onRemember, onSignOut, onSignedOut }: { client: Client; identity: Identity; sync: SyncState; remember: boolean; onRemember: (remember: boolean) => void; onSignOut: (forget?: boolean) => void; onSignedOut: () => void }) {
  const location = useLocation();
  const path = location.pathname.split("/").filter(Boolean);
  // Keyed by the group: another group is another screen, with nothing of the last one left on it.
  if (path[0] === "g" && GROUP_ID.test(path[1] ?? "")) return <Group key={path[1]} client={client} groupId={path[1]} userId={identity.id} sync={sync} path={path.slice(2)} />;
  if (location.pathname === "/approvals") return <Approvals client={client} sync={sync} />;
  if (location.pathname === "/browser") return <ThisBrowser client={client} identity={identity} remember={remember} onRemember={onRemember} onSignOut={onSignOut} onSignedOut={onSignedOut} sync={sync} />;
  if (path[0] === "join") return <Join client={client} link={location.pathname + location.hash} sync={sync} />;
  return <Groups client={client} sync={sync} />;
}

/** What being offline means, where the indicator says it. */
export const OFFLINE = "The server could not be reached. What is written here waits and goes with the next sync that gets through.";

/** The frame of every screen: the brand, the navigation and, signed in, the sync indicator. */
export function Shell({ children, signedIn, onLink, syncing, syncError, offline, notices }: { children: React.ReactNode; signedIn: boolean; onLink: ReturnType<typeof useLinkClick>; syncing?: boolean; syncError?: string; offline?: boolean; notices?: React.ReactNode }) {
  return (
    <>
      <header className="topbar">
        <a className="brand" href="/" onClick={onLink}>
          deappje
        </a>
        <nav>
          {signedIn && (
            <>
              <a href="/" onClick={onLink}>
                Groups
              </a>
              <a href="/approvals" onClick={onLink}>
                Approvals
              </a>
              <a href="/browser" onClick={onLink}>
                This browser
              </a>
              <span className="sync" title={[offline && OFFLINE, syncError].filter(Boolean).join(" ") || undefined}>
                {syncing ? "syncing…" : offline ? "offline" : syncError ? "sync failed" : ""}
              </span>
            </>
          )}
        </nav>
      </header>
      {notices}
      <main className="panel">{children}</main>
    </>
  );
}
