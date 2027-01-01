# Agent tasks

The ordered list of what is left after the scaffold. Each nanoservice's
items are in `docs/nanoservices/<name>.md`; this file is the whole-project
order. Tick items off as they land.

1. Read `AGENTS.md`, `docs/DIRECTIVE.md`, `docs/architecture.md`.
2. ~~Work through `docs/nanoservices/group.md` for `group`.~~ Done 2026-10-30.
3. ~~Work through `docs/nanoservices/device.md` for `device`.~~ Done 2026-10-30.
4. ~~Work through `docs/nanoservices/relay.md` for `relay`.~~ Done 2026-10-30.
5. ~~Work through `docs/nanoservices/storage.md` for `storage`.~~ Done 2026-10-30.
6. ~~Declare every message struct in `crates/messages/src/lib.rs` (the build names the missing ones).~~ Done 2026-10-30.
7. ~~Fill the proto messages under `proto/` and the field mapping in `api/src/services/`.~~ Done 2026-10-30.
8. Un-ignore the `#[ignore = "implement first"]` tests as each piece lands; keep `tests/effects_audit.rs` green.
9. ~~`regex_search unimplemented_step` — only the definitions left (one per crate) means the skeleton is filled.~~ Done 2026-10-30: none left.

The client core and the apps (`docs/01-deappje/05-deployment.md`, "The apps"), after the server:

10. ~~The toolchain check: the app modules loaded, `//...` green in the CI container.~~ Done 2026-10-30.
11. ~~`core/`, bottom up (`core/AGENTS.md`): the seams, the generator, the wire codec, the crypto, the envelope, the keyring, trust, the invite secret, the wasm build; the type schemas and the rebase, the local store and the outbox, the sync engine against `relay`'s contract with the multi-device harness, the note CRDT, the key exchange, the Connect and Kratos clients behind a transport seam, the `Core` facade, the UniFFI bindings and the in-memory server for the shells' tests.~~ Done 2026-10-30. Left in the core: the wasm-bindgen glue for the web client, the timeline projection, the calendar and balance derivations, export.
12. `android/` and `ios/` behind `--//:apps`, with `apps.yaml`.

Left by the security review of 2027-01-01, after the server's part of it (`security/server`; each
nanoservice's design record has the reasons under "What the security review of 2027-01-01
changed"):

13. `group`: `RevokeInvite` (admin) and a listing of a group's invites. Until then the only
    thing that revokes is the removal of a member (`02-group.md`, "A removal revokes").
14. `device`: end the Kratos session of a removed device: the session id on the `device` row,
    taken from the validated session at `RegisterDevice`, and a `revoke_session` adapter on the
    Kratos admin API with its simulator and audit (`02-device.md`, "Removing a device asks for a
    rotation").
15. `storage`: bound what one member can declare against the group's upload quota without
    uploading (a share per member, or the counter settled against the bucket's listing), and
    have the bucket itself refuse an overwrite once the provider honours `If-None-Match` and the
    clients send it (`02-storage.md`, "An upload never replaces a file").
16. ~~`core/` and its in-memory server: `already_exists` from `PresignUpload` read as
    uploaded; a rotation when a holder device is gone; a wrap whose wrapper changed taken
    again; the model in `core/src/harness/server.rs` in line with the handlers.~~ Done
    2027-01-01 (`security/core`). Left of it: a signature of the writing device inside each
    value, checked against the author and the role on receive, after which a viewer may answer
    history again (`02-relay.md`, "History requests").

Left by the same review after all of it was merged (2027-01-01), most severe first; the
reasons are in `02-device.md`, "Implementation record, 2027-01-01", and in the places named:

17. `core/` with `relay`: deletions, order, the eviction floor and an object's version are not
    authenticated, so a lying server can make devices drop, re-order or roll back what they
    hold. It needs a sealed tombstone and a version inside the value.
18. `core/`: who is a member and whose a device is are the server's word; a device roster
    sealed in the group closes what the bound wrap does not.
19. `device`: a device whose wraps it cannot open can never ask again (`RequestGroupKeys`
    refuses one that holds any key row), and a wrap's `wrapped_by_public_key` is empty once the
    wrapping device is removed; `relay` still counts viewers' devices as holders of history
    they may not serve; `proto/device/v1/device.proto` still says "HPKE Auth mode".
20. The phones: an opened invite link asks "Join this group?" before it joins (the browser's
    Join screen does); the sign-in's return over `deappje://` becomes a claimed https link
    (an Android App Link, an iOS https callback), after which Kratos allows only that.
21. `frontend/react`: `form-action` in the page's policy, once a real sign-in with Basable was
    walked under it; the device key as a non-extractable WebCrypto key, which needs a
    `DeviceKey` seam whose `dh_bytes` can wait.
22. `k8s/`: Kratos on a Postgres login of its own (it shares `app`, which owns both
    databases); the workflow's third-party actions and downloaded tools pinned by hash; and
    the scope of the app pod's object-storage key, which the platform has to answer (whether
    it can write the public bucket the web client is served from).
