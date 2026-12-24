import { useEffect, useState } from "react";
import { Auth } from "./Auth";
import { type Client, COOKIE_SESSION, type CoreModule, describeError, type Identity, isRemembered, isUnreachable, openClient, setRemembered, SIGN_OUT_URL } from "./core";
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

/**
 * The app. `open` is how the core is opened and `leave` how the page goes
 * to another one: this browser's own unless a test stands in for the
 * server and for the navigation jsdom does not do.
 */
export function App({ module, open = openBrowser, leave = (url) => window.location.assign(url) }: { module: CoreModule; open?: (module: CoreModule, remember: boolean) => Promise<Session>; leave?: (url: string) => void }) {
  const [remember, setRemember] = useState(isRemembered);
  const [session, setSession] = useState<Session | undefined>();
  const [failure, setFailure] = useState<unknown>();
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

  const chooseRemember = (value: boolean) => {
    setRemembered(value);
    setRemember(value);
  };

  /**
   * Signs out: the core ends its session, the sign-in screen shows at
   * once, and Kratos, which holds the cookie the core cannot read, ends
   * the browser's session and returns to the start.
   */
  const signOut = async () => {
    if (!session) return;
    const { core } = session.client;
    try {
      // A browser that is not remembered is a device for this one session: signed out, it is no
      // device of the person's any more, so the server forgets it and it forgets what it held.
      if (!session.client.remember) await core.removeDevice(await core.deviceId());
    } catch {
      // Not reachable: the device stays listed until it is taken out from another one.
    }
    try {
      await core.logout();
    } catch {
      // Signed out here either way; Kratos ends what is left.
    }
    signedOut();
  };

  /** The sign-in screen at once, and Kratos, which holds the cookie the core cannot read, ends the browser's session. */
  const signedOut = () => {
    if (!session) return;
    setSession({ client: session.client, identity: undefined });
    navigate("/", true);
    leave(SIGN_OUT_URL);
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
        <SignIn remember={remember} onRemember={chooseRemember} returnTo={joining ? window.location.origin + "/" : window.location.href} joining={joining} />
      </Shell>
    );
  }

  return (
    <Shell signedIn onLink={onLink} syncing={sync.syncing} syncError={sync.error} offline={sync.offline} notices={<Notices client={session.client} sync={sync} />}>
      {stale && <p className="notice">The server could not be reached. This is what the browser held when it last could; what you write is sent when it can be.</p>}
      <Screens client={session.client} identity={session.identity} sync={sync} remember={remember} onRemember={chooseRemember} onSignOut={() => void signOut()} onSignedOut={signedOut} />
    </Shell>
  );
}

const GROUP_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/**
 * The signed-in app: the screen the path names. `/g/<id>/…` is a group
 * and whatever of it follows, `/join/<code>#<secret>` an invite link
 * opened here; anything else is the list of groups.
 */
export function Screens({ client, identity, sync, remember, onRemember, onSignOut, onSignedOut }: { client: Client; identity: Identity; sync: SyncState; remember: boolean; onRemember: (remember: boolean) => void; onSignOut: () => void; onSignedOut: () => void }) {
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
