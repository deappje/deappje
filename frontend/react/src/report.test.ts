import { describe, expect, it } from "vitest";
import { describeError, NEWER_OBJECT, type SyncFailure, type SyncReport } from "./core";
import { failureWords, tell, unreachable } from "./report";

// What a sync's report has to tell, in the browser's words: the typed
// failures (SyncReport.failures), a refused note's text, and the core's
// refusal to rewrite an object a newer version of the app wrote.

const G = "00000000-0000-4000-8000-000000000001";
const H = "00000000-0000-4000-8000-000000000002";
const nameOf = (id: string) => (id === G ? "Harbour" : id === H ? "Hiking" : "a group");

function report(over: Partial<SyncReport>): SyncReport {
  return { changed: [], keys_received: [], started_over: [], invalid: [], pin_alerts: [], failed: [], failures: [], history_served: 0, edits_dropped: [], retention_swept: [], groups_gone: [], writes_refused: [], files_wanted: [], files_answered: [], keys_rotated: [], files_uploaded: 0, sharing_ended: [], ...over };
}

const words = (...failures: SyncFailure[]) => failureWords(report({ failures }), nameOf);

describe("sync failures", () => {
  it("a part of the server out of reach is being offline, and no failure to word", () => {
    const out = report({ failures: [{ group_id: G, kind: "unreachable" }] });
    expect(unreachable(out)).toBe(true);
    expect(failureWords(out, nameOf)).toBeUndefined();
    expect(unreachable(report({}))).toBe(false);
    expect(failureWords(report({}), nameOf)).toBeUndefined();
  });

  it("words each kind plainly, with the group it was for", () => {
    expect(words({ group_id: G, kind: "server_failed", detail: "internal: database is down" })).toBe("The server failed while syncing Harbour; the next sync tries again.");
    expect(words({ group_id: G, kind: "refused", code: "permission_denied", detail: "not a member" })).toBe("The server did not let this browser sync Harbour: you may no longer be in it, or you were signed out.");
    expect(words({ group_id: G, kind: "refused", code: "not_found", detail: "no such group" })).toBe("The server does not know Harbour any more.");
    expect(words({ group_id: G, kind: "refused", code: "invalid_argument", detail: "a value too large" })).toBe("The server refused part of the sync of Harbour (a value too large).");
    expect(words({ group_id: G, kind: "no_key" })).toBe("This browser holds no key of Harbour yet; a device that holds one approves it.");
    expect(words({ group_id: G, kind: "other", detail: "a value did not open" })).toBe("Part of the sync of Harbour did not go (a value did not open).");
    expect(words({ kind: "server_failed" })).toBe("The server failed while syncing; the next sync tries again.");
    expect(words({ kind: "other" })).toBe("Part of the sync did not go.");
  });

  it("says what did not go beside being offline, each thing once", () => {
    const mixed = report({
      failures: [
        { group_id: G, kind: "unreachable" },
        { group_id: H, kind: "server_failed", detail: "a" },
        { group_id: H, kind: "server_failed", detail: "b" },
        { group_id: G, kind: "no_key" },
      ],
    });
    expect(unreachable(mixed)).toBe(true);
    expect(failureWords(mixed, nameOf)).toBe("The server failed while syncing Hiking; the next sync tries again. This browser holds no key of Harbour yet; a device that holds one approves it.");
  });
});

describe("a refused write", () => {
  it("of a note says the note's text as the person had it, which its body of bytes cannot", () => {
    const told = tell(
      report({ writes_refused: [{ group_id: G, object_id: "n", write: "create", reason: "permission denied", body: { type: "NoteUpdate", fields: { update: [1, 2, 3], seq_hint: 0 } }, text: "tent\nstove" }] }),
      nameOf,
      1,
    );
    expect(told.map((n) => n.text)).toEqual(["What you wrote in Harbour was not accepted (permission denied), and is not there any more: “tent\nstove”"]);
  });
});

describe("an object a newer version wrote", () => {
  it("is refused in plain words: update the app to edit it", () => {
    const refused = Object.assign(new Error("object 1 is schema version 3 and this core reads 2"), { name: "CoreError", kind: "newer_object" });
    expect(describeError(refused)).toBe(NEWER_OBJECT);
    expect(NEWER_OBJECT).toBe("This was changed in a newer version of deappje. Update the app to edit it: in a browser, reloading the page does that.");
    // Any other refusal keeps the core's words.
    expect(describeError(Object.assign(new Error("only its author edits a post"), { name: "CoreError", kind: "forbidden" }))).toBe("only its author edits a post");
  });
});
