import { describe, expect, it } from "vitest";
import { endBrowserSession, endSession, type Http, LOGOUT_FLOW_URL, LOGOUT_URL, logoutToken, SignOutFailed } from "./session";
import { failure, kratosModel } from "./testing";

// Signing out of the cookie's session (session.ts), against Kratos's
// answers as v26.2.0 gives them (`kratosModel`).

describe("ending the browser's session", () => {
  it("asks the logout flow for the session's token and ends the session with it, both with the cookie and for JSON", async () => {
    const kratos = kratosModel();
    const seen: RequestInit[] = [];
    const http: Http = (input, init) => {
      seen.push(init ?? {});
      return kratos.http(input, init);
    };
    const token = await logoutToken(http);
    expect(token).toBe("ory_lo_model");
    // The flow alone ends nothing: it is what the app used to go to as a page, and the session lived on.
    expect(kratos.signedIn).toBe(true);
    await endSession(token!, http);
    expect(kratos.signedIn).toBe(false);
    expect(kratos.asked).toEqual([`GET ${LOGOUT_FLOW_URL}`, `GET ${LOGOUT_URL}?token=ory_lo_model`]);
    for (const init of seen) {
      expect(init.credentials).toBe("include");
      expect(new Headers(init.headers).get("accept")).toBe("application/json");
      expect(init.cache).toBe("no-store");
    }
  });

  it("does both steps in one call, and is nothing when the browser holds no session", async () => {
    const kratos = kratosModel();
    await endBrowserSession(kratos.http);
    expect(kratos.signedIn).toBe(false);
    // Signed out already: the flow says so, and nothing more is asked.
    expect(await logoutToken(kratos.http)).toBeUndefined();
    await endBrowserSession(kratos.http);
    expect(kratos.asked).toEqual([`GET ${LOGOUT_FLOW_URL}`, `GET ${LOGOUT_URL}?token=ory_lo_model`, `GET ${LOGOUT_FLOW_URL}`, `GET ${LOGOUT_FLOW_URL}`]);
  });

  it("fails, saying why, when Kratos cannot be asked or refuses: the session is not said to be over", async () => {
    const kratos = kratosModel();
    kratos.setDown("offline");
    const offline = await failure(endBrowserSession(kratos.http));
    expect(offline).toBeInstanceOf(SignOutFailed);
    expect((offline as SignOutFailed).reason).toBe("the sign-in service could not be reached");
    kratos.setDown(503);
    expect(((await failure(endBrowserSession(kratos.http))) as SignOutFailed).reason).toBe("the sign-in service answered 503");
    kratos.setDown(undefined);
    // A token that is not the session's is refused, and the session stays.
    expect(((await failure(endSession("another", kratos.http))) as SignOutFailed).reason).toBe("the sign-in service answered 403");
    expect(kratos.signedIn).toBe(true);
    // The flow is there but the logout is not answered: failed, not signed out.
    const token = await logoutToken(kratos.http);
    kratos.setDown(502);
    expect(await failure(endSession(token!, kratos.http))).toBeInstanceOf(SignOutFailed);
    kratos.setDown(undefined);
    expect(kratos.signedIn).toBe(true);
    // A session that ended in between is over all the same.
    await endBrowserSession(kratos.http);
    await endSession(token!, kratos.http);
  });

  it("takes the token, never the address: the logout is asked on this origin whatever the flow names", async () => {
    const asked: string[] = [];
    const flow = (body: unknown): Http => async (input) => {
      asked.push(String(input));
      return asked.length % 2 === 1 ? new Response(JSON.stringify(body), { status: 200 }) : new Response(null, { status: 204 });
    };
    // Kratos builds `logout_url` from its configured base URL, which may name another host than the page's.
    await endBrowserSession(flow({ logout_url: "https://elsewhere.example/.ory/self-service/logout?token=t1", logout_token: "t1" }));
    // Without the token beside it, the token is read out of the address.
    await endBrowserSession(flow({ logout_url: "https://elsewhere.example/.ory/self-service/logout?token=t%202" }));
    expect(asked).toEqual([LOGOUT_FLOW_URL, `${LOGOUT_URL}?token=t1`, LOGOUT_FLOW_URL, `${LOGOUT_URL}?token=t%202`]);
    // Neither: there is nothing to end the session with.
    expect(((await failure(logoutToken(flow({})))) as SignOutFailed).reason).toBe("the sign-in service answered a logout flow without a token");
    expect(await failure(logoutToken(async () => new Response("<html>", { status: 200 })))).toBeInstanceOf(SignOutFailed);
  });
});
