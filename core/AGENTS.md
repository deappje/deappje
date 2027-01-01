# core

The client core: what every device runs identically, whatever its shell
(`docs/01-deappje/01-architecture.md`, "The shells"; `02-device.md` for
the keys; `02-relay.md` for the sync it will speak; `06-object-types.md`
for the values). Its own Cargo workspace and its own crate hub
(`core_crates` in `MODULE.bazel`): `core/Cargo.toml` says why it is apart
from the server's.

## Rules

1. **The core never reads a clock, draws randomness or holds a device's
   private key.** Those come through the seams in `src/shell.rs`
   (`Clock`, `Random`, `DeviceKey`); the core seeds its own generator once
   (`src/rng.rs`) and delegates the Diffie-Hellman step of HPKE to the
   device key. A test implements the seams in software, so every output is
   fixed by a seed.
2. **Every dependency builds for wasm32-unknown-unknown and the phone
   triples** (the hub is resolved for all of them) and draws no randomness
   of its own: no `getrandom`, no `rand` with an OS backend. The one
   exception is `yrs`'s `fastrand`, which the core never relies on (every
   `Doc` gets a client id from `CoreRng`); it reaches the browser's entropy
   through getrandom's `js` feature, so the wasm build still links.
3. **The server sees bytes.** An object's value leaves this crate only as
   an `Envelope` (`src/envelope.rs`); a group key leaves it only wrapped
   (`src/keyring.rs`); an invite secret leaves it only as a link fragment or
   a tag (`src/invite.rs`).
4. **Nothing about keys rests on the server's word.** The server names
   the devices, hands over their public keys (`wrapped_by_public_key`,
   since 2026-10-30: a device that holds nothing yet cannot list the
   holders to learn it), lists the members and the requests. So a wrap is
   made and opened only under a secret the two devices held before it
   (`src/keyring.rs`, since 2027-01-01): a device the server names opens
   nothing, and a wrap the server makes is taken by nobody. Nothing is
   wrapped without a person (`approve_key_request`, `approve_pairing`,
   `add_member`, `rotate_keys`) except the rotation, whose wraps only a
   holder of the generation before can open. A changed key under a known
   device id is refused and surfaced (`src/trust.rs`), never adopted
   silently, and a device is pinned only once a wrap of its making has
   opened or this device has wrapped for it.
5. **What a screen shows that no object holds is derived here, once.** A
   shell never computes a balance, a tally, an unread count, the calendar,
   the timeline's folding, an export or what a QR says
   (`docs/01-deappje/07-shells.md`). A derivation is a pure function over
   the rows the device holds, in a module of its own, with the rule it
   follows in the module's first lines; `Core` hands it the rows and the
   bindings carry the answer. Same rows, same answer, on every device.

## Files

| File | Responsibility |
|---|---|
| `src/shell.rs` | The seams: `Random`, `Clock`, `DeviceKey`, `Storage` (named blobs the core writes through); `SoftwareDeviceKey`, `MemoryStorage`, `FixedClock`, `SeededRandom` for tests and the browser without "remember this browser". |
| `src/rng.rs` | `CoreRng`: ChaCha20 seeded from the shell; `rand_core` impls for the crates that take a generator. |
| `src/wire.rs` | The protobuf wire format: encode, decode, fields by number. The envelope is written here, and the rebase will work at this level. |
| `src/crypto/` | `hash` (SHA-256, HMAC), `aead` (XChaCha20-Poly1305 for values and blobs; ChaCha20-Poly1305 for HPKE), `hpke` (RFC 9180 Auth and AuthPSK mode, DHKEM X25519 / HKDF-SHA256 / ChaCha20-Poly1305, by hand so the device key stays behind its seam; tested against the `hpke` crate both ways in both modes). |
| `src/ids.rs` | Random ids from the generator; the UUIDv5 singletons (`group_profile`, `member_profile`, `general_pool`, `reaction`, `vote`, `location`: "location/" and the user id's 16 bytes). |
| `src/envelope.rs` | `Header { object_type, schema_version, key_id }`, `Envelope { header, nonce, ciphertext }`: seal and open under a group key with the group id, the object id and the header as associated data; `peek` reads the header without a key. |
| `src/keyring.rs` | `GroupKey`, `WrapIds`, the wrap in its second format (`wrap`/`unwrap`: `0x02 ‖ kind ‖ …`, HPKE AuthPSK under a key derived from what the two devices share, which is the wrap's `Binding`: `Chain` an earlier generation, `Invite` the link's secret, `Pairing` the code's, `Parent` the parent's key, `Own` nothing; `Shared` is that secret in hand; the plaintext is the key and a roster of who has held it) and in its first (`unwrap_legacy`: 80 bytes, HPKE Auth, opened only where the device key is proof), `WrapForm::of` to tell them apart, `Keyring` (every generation per group, `latest`, the device each key came from, and the keys a generation held before another took its place, which `open_with` still reads under). The format and why are at the top of the file and in `02-device.md`. |
| `src/trust.rs` | `fingerprint` (SHA-256 of the public key, twelve symbols `xxxx-xxxx-xxxx`; `fingerprint_of_digest` for what carries the hash), `Pins` (`check` refuses a changed key and pins on a wrap made for a device; `accept` pins a device whose wrap opened, and is the person's act for a changed key). |
| `src/invite.rs` | `InviteSecret` (16 bytes, the link's fragment in the code alphabet, the HMAC tag over the joining device's key), `join_link`, `parse_join_link`. |
| `src/schema.rs` | `ObjectType` (numbers, `Strategy`, `ParentRule`, `may_write`, `quiet`: the types whose writes wake nobody, `Location`), `FieldKind`/`ElementKey`/`FieldSpec`/`Schema` for the rebase, `FieldValue`/`Scalar`/`Element`/`Message`/`Object` (typed fields over the wire codec, proto3 defaults absent, `Option` for presence), the `message!` and `wire_enum!` macros, `Meta` (fields 1-4: parent, author, authored_at, edited_at), `Document<T>` (seal/open/validate). |
| `src/types.rs` | Every object type as a `message!` body with `impl Object` (number, invariants): `FileRef` (slot, hash, size, key, and since version 2 of its two owners the file's `name` and `media_type`, which the shell sets on the reference `upload_file` or `attach_file` answers), `Geo`, `Birthday`, the enums, `Location` (type 81, a member's position: no `ObjectBody` and no binding of its own); `ObjectType::schema()` and `validate_value()` dispatch by number. Own fields start at 10; all at schema version 1 but `Photo` and `TicketShare`, at 2. |
| `src/rebase.rs` | `diff` (base → local, per singular field and per element by key), `apply` (onto current, unknown fields pass through), `rebase` (by strategy: singleton and append-only go whole). The conformance cases of `03-testing.md` are its tests. |
| `src/api.rs` | `Code` (the Connect answer codes) and `ApiError`: what every seam to the server answers with; the engines act on the code. |
| `src/relay.rs` | The relay's contract as values (`Entry`, `PushEntry`, `PushResult`, `ChangeSet`, `Head`, `HistoryRequest`) and the `Relay` seam (async; Connect for the shells, the model for tests); `push_objects` takes `quiet`. |
| `src/keys.rs` | The key exchange over the `Devices` seam (`device`'s contract): `KeyExchange::register`, `create_group_key` (generation 1 wrapped for the minting device, `Own`), `request_keys` (with the invite's tag), `pending_requests` (fingerprint + whether the invite tag verifies; `pending_requests_of` on a listing already fetched), `approve` (one wrap per generation held, each bound to the `Shared` the caller established, the roster with the latest, the requester pinned), `receive` (every wrap opened under what it is bound to, out of `Held`: the invite each group was joined through, the pairing secret, the parents, the devices vouched for before the second format; in dependency order whatever the server's; a wrap for a generation held, from another device than it came from, is a generation that gave way and is taken again: `Received`, `Replaced`, `Unopenable`, `Pin` events; `take` on wraps already fetched), `rotate` (next generation for every holder, chained to the latest held; a lost race adopts; an id taken by wraps that do not open is stepped over once; a refusal after that is the error), `publish_to` (a subgroup's one generation published under the parent's key for devices that hold it, by the device that minted it, and nothing otherwise). Its tests play the server: a device it lists opens no rotation, a generation it seals is taken by nobody. |
| `src/approval.rs` | `ApprovalError`, a tap's own error type (`Gone`, `Changed`, `NeedsPairing`, `Failed`), and why a tap needs both what the screen showed and a shared secret. |
| `src/store.rs` | The local store: per group the rows (envelopes with the type and parent read out of the ones the device can open), the cursor, the `Phase` (New, CatchingUp, Holder), the outbox of `Pending { Op::Create / Edit / Delete }` with the sealed bytes, the base plaintext an edit was made from and, for a person's delete, the envelope the row held (`was`: what a final refusal puts back); written through to `Storage` and read back whole at `open`. `set_held` names the objects whose writes wait for something outside the log (a file not yet in the bucket); it is said before each sync and not kept. |
| `src/sync.rs` | The engine `Syncer`: `create`/`edit`/`delete` (the cascade over the children held) and `read`; `sync_group` by phase (join: ack 0, the window, a history request; catch up: read the request, page and ack as far as its `through_seq`, complete = the whole range, swept = start over (the next sync joins with the floor as it is now), while waiting only what is new since the last pull is fetched, the `history_ready` wake-up only hurries, a range the window still holds after another device's restore is `complete` on the spot (`HistoryPresent`); holder: pull, ack, drop tombstones every device passed, then push the outbox, parents before what was created under them and without what is held back, the writes of a quiet type (`ObjectType::quiet`) after the rest in pushes of their own marked `quiet`, with conflicts rebased up to three times, a tombstone dropping the edit, an invalid result parked for the user, and a write the relay refuses for good taken out and told (`Event::Refused`; which refusals are final is under "Invariants the engine keeps")); a device below the floor or refused an ack starts over and keeps its outbox for the replay, where an edit or a delete goes onto the object as fetched again or not at all; `serve_history` for holders (a request for one object is a request for its file: told as `Event::FileWanted`, never served by the engine, and answered with `claim_file_requests` and `complete_file_requests` once the file is back; `request_object` is the asking side); `history_ready` for the wake-up; `sweep_messages` (the retention sweep: every live `message` authored before a cutoff deleted with the children held, into the outbox). Its tests (`src/sync/tests.rs`) are the conformance scenarios and the randomised multi-device harness (four devices, outages, eviction and request sweeps, two absences longer than the window), forty seeds with wake-ups and twenty without. |
| `src/notes.rs` | `NoteDoc` over `yrs` (53-bit client id from the generator, byte offsets): `apply` a child's update, `set_text` (only the changed span is deleted and inserted), `session_update` (the delta since the session began), `end_session`; `Syncer::note_updates` (a note's live `note_update` children), `open_note` (every one applied, any order), `open_note_on` (only the ones of a base: the body an editor started from) and `save_note_session` (one child per save). |
| `src/proto.rs` | The API's messages (`proto/*/v1`) as `message!` structs with the protos' numbers: what the core sends and reads over Connect, no generated code. |
| `src/transport.rs` | The `Transport` seam: one HTTP request, bytes in and out (`fetch`, `URLSession`, `OkHttp`; a recorder in tests). |
| `src/connect.rs` | `Connect<T>`: unary POSTs to `/api/<package>.<Service>/<Method>` as `application/proto` with `connect-protocol-version: 1` and the session in `x-session-token`; the protocol's JSON error mapped to `Code` (the status when there is none, a bare 404 being a route the server lacks: `Unavailable`, never `NotFound`); `Relay` and `Devices` implemented over it; the group and storage services as methods (`Group`, `Membership`, `Invite`, `Presigned`). |
| `src/kratos.rs` | The native sign-in over Kratos's API flows under `/.ory/`: `start_login` (a flow with a session token exchange code, the `basable` OpenID method, the browser URL from the 422), `finish_login` (the exchange for the session token), `whoami`, `logout`. `KratosError::Unreachable` (the network, a proxy's 502 to 504) is no failed login: the facade says it as `Api` `unavailable`. |
| `src/facade.rs` | `Core`, the one object a shell holds, over the seams as `Arc<dyn ...>`: the device id minted and kept in the secrets, `restore_session`/`start_login`/`finish_login`/`logout`, `register_device`, `set_push_token`, groups (`create_group` with the first key, `create_invite` whose secret becomes an `invite_secret` object, `join` with the invite's tag (the link's secret kept until the keys are here), `pending_key_requests` (every request a person's; `needs_pairing` where a tap has nothing to bind the keys to) and `approve_key_request(request, device, fingerprint, invite_verified)` (what the screen showed, checked against the request as it stands; `ApprovalError`), `rotate_keys` (an error when nothing was published or adopted), members, `add_member` for a subgroup, `delete_group`, `forget_group`, `list_devices`, `remove_device`, `delete_account`), `sync` (keys received, every held group pulled and pushed, the retention sweep and its push, history served (never by a viewer), a history request nobody may answer given up, keys asked for where held none, the groups that are gone told) with a `SyncReport`, objects as `ObjectView` with an `ObjectBody` enum (one variant per type; singletons get their derived id; `list_objects_of` by type and parent without opening the rest; `ensure_general_pool`), notes (`read_note`, `save_note` = one session diffed against the note as it is; `open_note`/`save_note_session`/`close_note_session` for an editor that stays open across syncs: a session is the set of `note_update` children its text stands on, kept in memory, and a save diffs against exactly those), files (`upload_file`/`download_file`: XChaCha20 under a key of the file's own, nonce ‖ ciphertext in the bucket, AAD group ‖ object ‖ slot; the nonce is derived from the file's key, so a holder can make the same bytes again). One `async_lock::Mutex` around the state. `CoreError` is the bindings' error (its fields are `detail`, never `message`: Kotlin's `Throwable` owns that name; `kind()` is the variant's name as the browser carries it). The rules a shell relies on live here, refused with `CoreError::Forbidden` before the outbox: a viewer writes nothing (`GroupView.role`, remembered from every `list_groups`), an append-only type is never edited, a post, comment, message, member profile or per-user singleton is edited by its author only; a singleton created again (a second reaction, the general pool) is an edit; a viewer's `upload_file`, `attach_file` and `supply_file` are refused too (the storage service gives a viewer no upload URL, and the relay takes no answer to a file request from one, since 2027-01-01). `SyncReport` carries `history_served`, `edits_dropped`, `retention_swept`, `groups_gone`, `writes_refused`, `files_wanted`, `files_answered`, `keys_rotated`, `files_uploaded`, `sharing_ended` and `failures` (`SyncFailure { group_id, kind }`, `SyncFailureKind` one of `Unreachable`, `ServerFailed`, `Refused { code, detail }`, `NoKey`, `Other`: one per line of `failed`, which stays as the log line with the step that failed; every shell words what it shows from `failures`). `logout` ends every share this device runs, the positions' tombstones waiting for that person's next sync. `edit_object` refuses an object whose stored schema version is above the core's for its type (`CoreError::NewerObject`), before the outbox. A sync, per group: the next key generation when a member or a holder device is gone, the files that wait for the bucket, the log (twice when the retention sweep found something), history served, this device's file requests followed. A group that is not the user's any more is told, never dropped on the server's word: member devices are the store, and a server that lost its rows or lies must not empty them; `forget_group` is the person's act. |
| `src/facade/offline.rs` | What the device last heard from the server, for when it cannot be reached: `known_session` (the identity kept beside the session token), `known_groups` (the caller's role in every group of the last list, `r/<group>`) and `known_members` (`m/<group>`), each asking the server first and saying `fresh` or not. A refusal is an answer and is never papered over; "not signed in" signs the device out. |
| `src/facade/files.rs` | A file outside the bucket. Lost by it (28 days): `request_file` asks the holders through the relay's one-object history request and keeps the request (`q/<group>/<object>`), `SyncReport.files_wanted` tells a holder that writes (a viewer answers no request), `supply_file` seals the shell's bytes as the object names them, refuses anything else, claims, uploads and completes, `SyncReport.files_answered` tells the requester. Not in it yet: `attach_file` seals and keeps a file for the next sync (`f/<group>/<object>/<slot>`), `upload_queued` sends what waits before the group's log and holds back the writes whose file is still not there (a file the bucket holds already, byte for byte, is sent: `already_exists`; another file under its key refuses the write), `download_file` reads a waiting file from the storage. |
| `src/facade/location.rs` | Live location (`08-map.md`): `share_location` (this device's share and its end, `l/<group>`, nothing written yet), `stop_sharing`, `location_fix` (the minute and the 50 metres decided by `crate::location`, a `LocationFixReport` of what it wrote and ended), `sharing`, `live_locations`; per group at sync, the share ended at its end (`sharing_ended`) and positions an hour past theirs deleted. A position is never an object call's to write: `edit_object` and a create over its id are `Forbidden`, `delete_object` of one's own stops sharing, of another's is `Forbidden`. `src/facade/location_tests.rs` is F98. |
| `src/facade/rotation.rs` | The rotation after a member or a device is gone: per group, the users and the devices that have held the latest key generation (`w/<group>`: who it was minted for or what its wrap said, and everyone seen since), compared with the member list and the holder list at every sync; someone or something missing mints the next generation (`SyncReport.keys_rotated`), the server's one publisher per key id settling a race. A rotation that could not be published is an error of the sync and stays due. |
| `src/facade/hostile_tests.rs` | F100-F108 of `03-testing.md`: the server as the adversary, over the models' hostile calls, and the server's rules of 2027-01-01 as the core meets them. |
| `src/facade/followup_tests.rs` | F18, F19, F36-F39, F44, F51-F55 of `03-testing.md` over `ModelServer`, with the helpers of `derived_tests.rs`; the typed sync failures; an old reader shown a newer object (vectors sealed at a higher schema version) and refusing to rewrite it. |
| `src/facade/derived.rs` | `Core`'s derivations, each a call that asks the server nothing: `timeline`, `calendar`, `pool_balances`/`balances`/`expense_shares`, `poll_tally`, `unread`/`unread_counts`/`mark_seen` (and the markers' bookkeeping at open and after each group's sync), `export_group`/`export_all`, `pairing_code`; and `approve_pairing`, the one that does ask it. `src/facade/derived_tests.rs` is F70-F79 of `03-testing.md` over `ModelServer`. |
| `src/civil.rs` | Dates without a clock or a zone: `Date` over days since the epoch (proleptic Gregorian, UTC), `clamped` (29 February is the 28th in a year without one), `months_before` (the retention cutoff), `stamp` and `iso_instant` (text). |
| `src/timeline.rs` | The timeline projection: classify by type and parent (`TimelineKind`), fold per actor, kind and parent while each event is less than an hour after the entry's first, posts as entries of their own with their photos, comments and `reactions_on`; `title_of` an object in one line. Read off the rows as they are, so it is the same on every device; a value names its author and not its last editor, so `todo_ticked` has no actor. |
| `src/calendar.rs` | The calendar: events and member birthdays over a `Range` said as days (for all-day entries) and as instants (for timed ones), `yearly` expanded per year with a stable `key` per occurrence. An all-day event's `starts` and `ends` are midnight UTC of its first and last day, both inclusive. |
| `src/money.rs` | `shares` of an expense (largest remainder, ties to the lower user id), balances per pool and currency, `settle_up` (whoever owes most pays whoever is owed most), `archivable`; `split_expense` is exported free, for a form. |
| `src/polls.rs` | `tally`: one rule for `choice` and `dates` (an unanswered option is a no; one yes per vote unless `multi`; `leading` by yes then maybe; `closed` by the device's clock). |
| `src/unread.rs` | Unread counts per `GroupSection` against `Seen`, this device's markers (a seq per section, and the seqs of its own accepted writes above them), kept under `u/<group>` and never synced. |
| `src/export.rs`, `src/zip.rs` | The export bundle: a ZIP written by hand (stored, UTF-8 names, ZIP64 past 65 535 files; `read_stored` reads one back for the tests) with `README.txt`, `index.html`, and per group a page to read, `data.json` (format `deappje-export` version 1) and `media/`. The layout and `data.json` are documented at the top of `export.rs` and in the bundle's own README; change them with a new `FORMAT_VERSION`. |
| `src/location.rs` | When a fix is written (`due`: the first of a share, then a minute and 50 metres by `distance_m`, the haversine), `ended` and `stale` (an hour past the end), and `live` (the positions to show: before their end, each under its writer's id, as `LiveLocation`). |
| `src/pairing.rs` | `PairingCode` (`deappje://pair/<device id>/<SHA-256 of its public key>/<its pairing secret>`: text, parse, the fingerprint it shows, whether a key matches; the secret is what a wrap made for the scan is bound to, and a code without one is none) and `PairingError`, the scan's own error type. |
| `src/wasm.rs` | The browser's bindings (wasm32 only): `Core`, `SoftwareDeviceKey` and `ModelServer` as wasm-bindgen classes, every facade method a Promise under its camelCase name but the sharing calls of live location (a browser shows positions with `liveLocations` and shares none, `08-map.md`, L8), `splitExpense` free, the seams as duck-typed JS objects, a `typescript_custom_section` declaring the records, `ObjectBody` as a discriminated union, `CoreError` (`kind`, `code`) and `PairingError`. The derivations' records cross through serde with the core's field names; their enums are snake_case strings (`"photo_added"`, `"chat"`). `frontend/react` copies the glue into `src/wasm/`. |
| `src/harness/` | `RelayModel` (`relay`'s handlers and sweeps rule for rule in memory with a movable clock, membership and the wake-ups `device` would push, none for a `quiet` push, whose objects `quiet_pushes` lists), `DevicesModel` (`device`'s key handlers: registration, requests, fulfilment of held keys only, publishing with the one-publisher rule and the generation that gives way when its publisher is gone, the holder list of members' devices only, `rotate` after a removed device; and a server that lies: `swap_public_key`, `plant_device`, `plant_wrap`, `plant_request`, `swap_request_device`, `wraps_for`) and `ModelServer` (the whole server behind the `Transport` seam: Connect over both models and a group model, the session from the token header, Kratos's whoami, a bucket for the presigned URLs; AddMember, DeleteGroup, DeleteAccount and RemoveDevice as the handlers answer them, a relay call refused for a device that is not the caller's, an object's identity its group and its id, history claimed and pushed by a role that writes only, a member's removal revoking the group's and its subgroups' invites, `lie_parent` and `hide_member` for a server that lies about its groups, presigning as `storage`'s handler has it (no upload for a viewer, the key's exact shape, the slots `full` and `file` and their 25 MiB, `already_exists` for a key that holds a file; the quota is not modelled), the group purge and the account purge done at once instead of over passes); `block_on` for futures that never wait. Public so the shells' tests can drive them: `ModelServer` is a UniFFI object and a `Transport` (`ModelServer.open(baseUrl, seed)`, `signIn(token, userId)`, `signOut(token)`, `hasBlob`, `advance(ms)`, `sweep()`, `expireFiles()` (the bucket's 28 days, on the model's clock), `setOutage` (the relay and the device service), `setOutageOf(part, outage)` (one of `group`, `relay`, `device`, `storage`, `bucket`, `kratos`) and `setOffline` (no request is answered at all)), so a Swift or Kotlin test opens a `Core` over it with `setSessionToken` in place of a login. |

## Wake-ups

A push is a hurry-up, never a message: every reason maps to a `Core` call
the shell makes anyway on the foreground and on a timer, and the browser,
which gets no push, makes only then. The payload is a string map with
`reason` and ids (`nanoservices/device/src/push.rs`).

| reason | the shell calls |
|---|---|
| `head`, `keys`, `rotate`, `history` | `sync` |
| `key_request` | `pending_key_requests`, and shows the approvals it lists |
| `history_ready` | `history_ready(request_id, through_seq, complete)`, then `sync` |

A dropped push loses nothing: `sync` fetches wrapped keys first, rotates
where a member is gone (what `rotate` hurries), reads every history
request of its own, serves others', and pulls every held group;
`pending_key_requests` is the approver's list, which the shell asks for on
every foreground since no sync lists it, and no sync answers a request:
every one is a person's (since 2027-01-01 a subgroup's too). What a sync
cannot do alone it says in its report, and
the shell acts on it after every sync, whatever woke it:

| in the `SyncReport` | the shell |
|---|---|
| `files_wanted` (what `history` hurries when the request is for one object) | where it still has the file's bytes, `supply_file(group, object, bytes)` |
| `files_answered` (what `history_ready` hurries for a file) | `restored`: `download_file` again; otherwise the file is gone |
| `writes_refused` | tells the person what did not go, with the `body` it kept (and for a note's writing its `text`) |

## Builds

- `//core:core` and `//core:core_test`: the host library and its tests, in
  the scaffold's `bazel test //...`.
- `//core:core_wasm`: the cdylib for wasm32 with wasm-bindgen's glue, for
  the web client; it builds in CI so a dependency without a wasm build
  fails there. `wasm-bindgen` is pinned to the version of the CLI that
  `rules_rust_wasm_bindgen` runs (the bindgen format must match exactly).
- `//core:bindings_kotlin` and `//core:bindings_swift`: the UniFFI
  bindings, generated from a host build of the library (`:core_host`) by
  `//core/tools/bindgen:uniffi-bindgen`, a binary of this repository over
  `uniffi_bindgen` without cargo metadata (its own workspace and hub,
  `bindgen_crates`). Generated on every host build, so an export the
  generator cannot bind fails before any app build. The Android and iOS
  libraries themselves come with the apps (`docs/01-deappje/05-deployment.md`).

## The bindings

- Every seam (`Random`, `Clock`, `Secrets`, `DeviceKey`, `Storage`,
  `Transport`) is a UniFFI foreign trait: Swift and Kotlin implement it,
  the core holds an `Arc<dyn ...>`. The `MaybeSendSync` supertrait is
  `Send + Sync` off the browser and nothing on it, so the same traits serve
  wasm. `Transport::send` is async and boxed through `async-trait`.
- Every `message!` struct and `wire_enum!` is a record or enum of the
  bindings (`derive(uniffi::Record)` / `uniffi::Enum` behind
  `cfg(not(wasm32))`), and a wire enum's variants are declared in wire
  order from 0 (checked at compile time), since the derive takes no
  discriminant from a macro. Ids cross as text (`uniffi::custom_type!` on
  `Uuid`). Async exports must be `Send`: no `RefCell` in anything a `Core`
  method holds across an await.
- `uniffi`'s macros read `Cargo.toml` at compile time: it is `compile_data`
  of every core target.

- **A new failure is a new error type, not a new `CoreError` variant.**
  A shell matches `CoreError` exhaustively (Kotlin's `when` over
  `CoreException` has no `else`), so a variant added here stops it
  compiling: `PairingError` is the scan's own, `ApprovalError` the
  tap's (2027-01-01). The one exception so far,
  `NewerObject` (2026-12-24), came with its line in each phone's match
  (`AppModel.describe`, `ErrorText.describe`, the iOS tests' `kind`) in
  the same change, so no shell stopped compiling. A record may grow a field
  (`SyncReport` did, several times) as long as no shell constructs it;
  one a shell does construct (`GroupView`, in the phones' tests) gets a
  new call with a record of its own instead (`known_groups`). A field
  added to a record a shell may build gets a default in the bindings
  (`#[uniffi(default = "")]`, and `#[serde(default)]` for the browser),
  as `FileRef`'s `name` and `media_type` have.
- **A name the bindings export is a name in every shell's namespace.** The
  iOS shell imports the bindings beside SwiftUI: a record called `Section`
  would make every `Section { }` in a view ambiguous, which is why the
  unread sections are `GroupSection`. Check a new name against SwiftUI,
  Foundation and Compose before exporting it.

## What the device keeps

Everything goes through the `Storage` seam under a prefix: `g/<group>/s`,
`g/<group>/o/<object>` and `g/<group>/p/<object>` (the store: state, rows,
outbox), `k/<group>/<key id>` (group keys: the 32 bytes and, where it is
known, the 16 of the device the key came from; `k/<group>/<key id>/<n>`
for a key that generation held before another took its place), `p/<device>`
(pinned public keys), `v` (the wrap format this store has been opened
with, and the devices whose first-format wraps are still opened: the ones
pinned before 2027-01-01, written once), `j/<group>` (the invite the group
was joined through and its secret, until the group's keys are here),
`t/<group>` (a subgroup's parent, as the device first heard it, so a
subgroup's activity shows in its parent's timeline offline, and its keys
can be sealed under the parent's), `u/<group>`
(what this device has seen: the unread markers), `r/<group>` (the caller's
role in the group as the server last listed it; a group the last list did
not name has none), `m/<group>` (its members as last listed), `w/<group>`
(the key generation held as the latest, and the users and devices that
have held it: what makes a rotation due), `q/<group>/<object>` (a request made for
a file the bucket lost, until it is answered), `f/<group>/<object>/<slot>`
(a file attached and not yet in the bucket, sealed), `l/<group>` (this
device shares its position there, until the eight bytes say). Forgetting a group
(`leave_group`, `delete_group`, `forget_group`, the removal of this device,
`delete_account`) removes all of these with its rows and keys. Nothing
under `t/`, `u/`, `r/`, `m/`, `w/`, `q/`, `j/` and `l/` ever leaves the
device, and what is under `f/` leaves it only as the file it is. In the
secrets, beside the device id and the session token: `identity`, who the
session last signed in as (forgotten with the token), and
`pairing_secret`, what this device's pairing code carries (another one
once the device is taken off the account).

## Adding a field or a type

A field: add it to the `message!` body with the next number, bump that
type's `SCHEMA_VERSION` (for a field of a message several types embed,
every type that embeds it: `FileRef`'s went into `Photo` and
`TicketShare`), never reuse a number. A type: a new number in its
feature block in `object_types!`, a body in `types.rs`, both dispatch
matches. A breaking change is a new type number, never a repurposed field.

## Invariants the engine keeps

- A row's value is exactly what the server has at that seq: a device's own
  write is sealed once (in the op) and the row takes those bytes on accept.
- A push is preceded by a pull in the same sync, and a device's own rows
  that are the whole stretch after its cursor are acked without a pull.
- The outbox is never thrown away: not by a start-over, not by an outage,
  not by any answer that decides nothing. An entry leaves it only
  - by an accept;
  - by a tombstone: the edit is dropped and said so (`edits_dropped`);
  - by a replay onto an object that is gone: after a start-over an edit
    or a delete goes onto the object as the device fetched it again, with
    that row's seq as its base, or not at all;
  - by its person withdrawing it (deleting an object whose create has not
    been pushed);
  - by a refusal that is final, said so in `writes_refused` with the
    object, the kind of write, the server's reason and the body that did
    not go.
- Which refusals of a push are final (`Syncer::push`, read off
  `nanoservices/relay/src/handlers.rs`): `permission_denied` while the
  relay still counts the caller a member of the group (`GetHeads` names
  it), which is a viewer's push and refuses every entry of the group, the
  parked ones included; and `invalid_argument` or `failed_precondition`
  on a push of that one write alone (a value over a megabyte; an id that
  is another group's was one until 2027-01-01, since when an object is
  its group and its id). A batch refused with either goes again one write
  at a time, parents first, to find which. Nothing else is final:
  `unavailable`, `internal`, a session that ended, a caller who is no
  member any more (the group is told in `groups_gone` and its outbox
  stays with what the device holds), `behind_floor` (a start-over) and a
  conflict (a rebase) all leave the entry where it is.
- A refused write leaves the row as the server has it: a create's row
  goes, and the creates under it with it; an edit's row was the server's
  all along; a person's delete gets its envelope back, which the outbox
  keeps for that (`Op::Delete.was`, in the pending record's `sealed`). A
  delete the engine derived (a child of a tombstoned parent) has none: it
  is dropped without a word and its tombstone stays on the device.
- A write is pushed only once what it names outside the log is there: an
  object whose file waits for the bucket (`attach_file`) is held back
  with the creates under it (`Store::set_held`, said by the facade before
  the group's sync), and the rest of the outbox goes without them.
- A write is sealed once, when it is made, under the latest key the
  device then holds: a rotation in the same sync does not seal a waiting
  write again.
- A write of a quiet type (`ObjectType::quiet`: a position) is pushed in a
  batch of its own, marked `quiet`, after the rest of the outbox: it wakes
  nobody, and nothing that should wake rides with it.
- A singleton made again after it was deleted is an un-delete: an `Edit`
  on the tombstone's seq with an empty base, its row the device's own
  (seq 0, like a create's), never dropped as a create meeting a tombstone
  would be. A device that holds the tombstone writes it so at once; a
  per-user singleton's write that meets a tombstone it did not hold goes
  again on that seq (the later push wins it whole). A delete before the
  push withdraws it, a refusal for good puts the tombstone back, and a
  pull does not apply the tombstone it was made on. An object given back
  while its delete is still in the outbox withdraws the delete instead:
  the write is an edit of the row the server has.
- The store is consistent between any two relay calls: an outage returns
  `SyncError::Relay(Unavailable)` and the next sync continues.

## Still to come

- **Who edited.** A value names its author, not its last editor, so the
  timeline cannot say who ticked an item or changed an event and the
  unread counts take any edit of a shared object for someone else's. An
  `edited_by` among the common fields (number 5) would answer both; it is
  a schema change for every type and every shell at once.
- **A cache of opened rows.** Every derivation opens every row of the
  group at each call (`Inner::views`); fine for thousands of rows, not for
  a group of years. `unread` already opens only what is above its markers.
- **The full-size files in the export.** The bundle holds what the core
  holds: values and thumbnails. The files are the shell's cache and the
  bucket's four weeks; an export that fetches them needs a streamed
  archive, not one in memory.
- **Publishing a subgroup's keys at once, from any holder.** `add_member`
  publishes only a subgroup's single generation from the device that
  minted it: `PublishWrappedKeysRequest` takes one publisher per key id
  and lands a later generation only for a holder of the one before, so
  two generations cannot be handed over in one call and a device left
  with the first could never ask for the second (`RequestGroupKeys`
  refuses a device that holds any key). Everywhere else the device asks
  and a holder's person approves with a tap. A server call that hands
  every generation over atomically would close that; it does not exist.
- **What the security review of 2026-12-31 left open in the core**
  (`02-device.md`, "Implementation record, 2027-01-01"): tombstones, the
  order of rows, the eviction floor and an object's version are not
  authenticated; a value names its author and proves nothing about who
  sealed it; who is a member and whose a device is are the server's
  word; a device that holds wraps it cannot open cannot ask again; a
  remembered browser keeps its keys unwrapped.
- **An answer to a subgroup's request without a tap.** It went on
  2027-01-01 because the parent and the parent's holders were the
  server's to name. With the wraps sealed under the parent's key a
  server alone gains nothing from it any more; what is missing to bring
  it back is the parent and the members' devices read from data sealed
  in the group.
- **A file sealed before its nonce was derived** (uploaded by a core
  older than `supply_file`) cannot be put back from its plaintext: the
  bytes come out different and `supply_file` refuses them. A shell that
  kept the sealed bytes could, through a call that takes them as they
  are; none exists.
- **A file attached and never named.** A file `attach_file` keeps whose
  object never gets the reference (a shell that stopped between the two
  calls) stays in the storage until the object is deleted, names another
  file or the group is forgotten: up to 25 MiB.
- **The upload quota in the model server.** `storage` refuses an upload
  over the group's 20 GiB a week with `resource_exhausted`, which the
  core reads as a failure to wait out (it is: the quota frees with time);
  the model never refuses for it, and `Code` has no name for it, so a
  shell cannot tell it from a failing server.
- **A `DeviceKey` that can wait** (a non-extractable WebCrypto key) and the
  core in a Web Worker; `frontend/react/README.md` says why.
