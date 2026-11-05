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
4. **A changed key under a known device id is refused and surfaced**
   (`src/trust.rs`), never adopted silently. A wrap is opened only under
   the pinned key of the device that made it, which the server hands over
   with the wrap (`wrapped_by_public_key`, since 2026-10-30): a device
   that holds nothing yet cannot list the holders to learn it.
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
| `src/crypto/` | `hash` (SHA-256, HMAC), `aead` (XChaCha20-Poly1305 for values and blobs; ChaCha20-Poly1305 for HPKE), `hpke` (RFC 9180 Auth mode, DHKEM X25519 / HKDF-SHA256 / ChaCha20-Poly1305, by hand so the device key stays behind its seam; tested against the `hpke` crate both ways). |
| `src/ids.rs` | Random ids from the generator; the UUIDv5 singletons (`group_profile`, `member_profile`, `general_pool`, `reaction`, `vote`). |
| `src/envelope.rs` | `Header { object_type, schema_version, key_id }`, `Envelope { header, nonce, ciphertext }`: seal and open under a group key with the group id, the object id and the header as associated data; `peek` reads the header without a key. |
| `src/keyring.rs` | `GroupKey`, `WrapIds`, `wrap`/`unwrap` (HPKE Auth, `info` = group ‖ key id ‖ recipient device ‖ wrapping device), `Keyring` (every generation per group, `latest`). |
| `src/trust.rs` | `fingerprint` (SHA-256 of the public key, twelve symbols `xxxx-xxxx-xxxx`; `fingerprint_of_digest` for what carries the hash), `Pins` (`check` refuses a changed key; `accept` is the person's act). |
| `src/invite.rs` | `InviteSecret` (16 bytes, the link's fragment in the code alphabet, the HMAC tag over the joining device's key), `join_link`, `parse_join_link`. |
| `src/schema.rs` | `ObjectType` (numbers, `Strategy`, `ParentRule`, `may_write`), `FieldKind`/`ElementKey`/`FieldSpec`/`Schema` for the rebase, `FieldValue`/`Scalar`/`Element`/`Message`/`Object` (typed fields over the wire codec, proto3 defaults absent, `Option` for presence), the `message!` and `wire_enum!` macros, `Meta` (fields 1-4: parent, author, authored_at, edited_at), `Document<T>` (seal/open/validate). |
| `src/types.rs` | Every object type as a `message!` body with `impl Object` (number, invariants): `FileRef`, `Geo`, `Birthday`, the enums; `ObjectType::schema()` and `validate_value()` dispatch by number. Own fields start at 10; all at schema version 1. |
| `src/rebase.rs` | `diff` (base → local, per singular field and per element by key), `apply` (onto current, unknown fields pass through), `rebase` (by strategy: singleton and append-only go whole). The conformance cases of `03-testing.md` are its tests. |
| `src/api.rs` | `Code` (the Connect answer codes) and `ApiError`: what every seam to the server answers with; the engines act on the code. |
| `src/relay.rs` | The relay's contract as values (`Entry`, `PushEntry`, `PushResult`, `ChangeSet`, `Head`, `HistoryRequest`) and the `Relay` seam (async; Connect for the shells, the model for tests). |
| `src/keys.rs` | The key exchange over the `Devices` seam (`device`'s contract): `KeyExchange::register`, `create_group_key` (generation 1 wrapped for the minting device), `request_keys` (with the invite's tag), `pending_requests` (fingerprint + whether the invite tag verifies), `approve` (one wrap per generation held, the requester pinned), `receive` (every wrap opened under the pinned wrapper's key: `Received`, `Unopenable`, `Pin` events), `rotate` (next generation for every holder; a lost race adopts). |
| `src/store.rs` | The local store: per group the rows (envelopes with the type and parent read out of the ones the device can open), the cursor, the `Phase` (New, CatchingUp, Holder), the outbox of `Pending { Op::Create / Edit / Delete }` with the sealed bytes and the base plaintext an edit was made from; written through to `Storage` and read back whole at `open`. |
| `src/sync.rs` | The engine `Syncer`: `create`/`edit`/`delete` (the cascade over the children held) and `read`; `sync_group` by phase (join: ack 0, the window, a history request; catch up: read the request, page and ack as far as its `through_seq`, complete = the whole range, swept = start over (the next sync joins with the floor as it is now), while waiting only what is new since the last pull is fetched, the `history_ready` wake-up only hurries, a range the window still holds after another device's restore is `complete` on the spot (`HistoryPresent`); holder: pull, ack, drop tombstones every device passed, then push the outbox with conflicts rebased up to three times, a tombstone dropping the edit, an invalid result parked for the user); a device below the floor or refused an ack starts over and keeps its outbox for the replay; `serve_history` for holders; `history_ready` for the wake-up; `sweep_messages` (the retention sweep: every live `message` authored before a cutoff deleted with the children held, into the outbox). Its tests (`src/sync/tests.rs`) are the conformance scenarios and the randomised multi-device harness (four devices, outages, eviction and request sweeps, two absences longer than the window), forty seeds with wake-ups and twenty without. |
| `src/notes.rs` | `NoteDoc` over `yrs` (53-bit client id from the generator, byte offsets): `apply` a child's update, `set_text` (only the changed span is deleted and inserted), `session_update` (the delta since the session began), `end_session`; `Syncer::open_note` (every live `note_update` child applied, any order) and `save_note_session` (one child per session). |
| `src/proto.rs` | The API's messages (`proto/*/v1`) as `message!` structs with the protos' numbers: what the core sends and reads over Connect, no generated code. |
| `src/transport.rs` | The `Transport` seam: one HTTP request, bytes in and out (`fetch`, `URLSession`, `OkHttp`; a recorder in tests). |
| `src/connect.rs` | `Connect<T>`: unary POSTs to `/api/<package>.<Service>/<Method>` as `application/proto` with `connect-protocol-version: 1` and the session in `x-session-token`; the protocol's JSON error mapped to `Code` (the status when there is none, a bare 404 being a route the server lacks: `Unavailable`, never `NotFound`); `Relay` and `Devices` implemented over it; the group and storage services as methods (`Group`, `Membership`, `Invite`, `Presigned`). |
| `src/kratos.rs` | The native sign-in over Kratos's API flows under `/.ory/`: `start_login` (a flow with a session token exchange code, the `basable` OpenID method, the browser URL from the 422), `finish_login` (the exchange for the session token), `whoami`, `logout`. |
| `src/facade.rs` | `Core`, the one object a shell holds, over the seams as `Arc<dyn ...>`: the device id minted and kept in the secrets, `restore_session`/`start_login`/`finish_login`/`logout`, `register_device`, `set_push_token`, groups (`create_group` with the first key, `create_invite` whose secret becomes an `invite_secret` object, `join` with the invite's tag, `pending_key_requests`/`approve_key_request`, `rotate_keys`, members, `add_member` for a subgroup, `delete_group`, `forget_group`, `list_devices`, `remove_device`, `delete_account`), `sync` (keys received, every held group pulled and pushed, the retention sweep and its push, history served, keys asked for where held none, the groups that are gone told) with a `SyncReport`, objects as `ObjectView` with an `ObjectBody` enum (one variant per type; singletons get their derived id), notes (`read_note`, `save_note` = one session), files (`upload_file`/`download_file`: XChaCha20 under a key of the file's own, nonce ‖ ciphertext in the bucket, AAD group ‖ object ‖ slot). One `async_lock::Mutex` around the state. `CoreError` is the bindings' error (its fields are `detail`, never `message`: Kotlin's `Throwable` owns that name; `kind()` is the variant's name as the browser carries it). The rules a shell relies on live here, refused with `CoreError::Forbidden` before the outbox: a viewer writes nothing (`GroupView.role`, remembered from every `list_groups`), an append-only type is never edited, a post, comment, message, member profile or per-user singleton is edited by its author only; a singleton created again (a second reaction, the general pool) is an edit. `SyncReport` carries `history_served`, `edits_dropped`, `retention_swept` and `groups_gone`. A group that is not the user's any more is told, never dropped on the server's word: member devices are the store, and a server that lost its rows or lies must not empty them; `forget_group` is the person's act. |
| `src/facade/derived.rs` | `Core`'s derivations, each a call that asks the server nothing: `timeline`, `calendar`, `pool_balances`/`balances`/`expense_shares`, `poll_tally`, `unread`/`unread_counts`/`mark_seen` (and the markers' bookkeeping at open and after each group's sync), `export_group`/`export_all`, `pairing_code`; and `approve_pairing`, the one that does ask it. `src/facade/derived_tests.rs` is F70-F79 of `03-testing.md` over `ModelServer`. |
| `src/civil.rs` | Dates without a clock or a zone: `Date` over days since the epoch (proleptic Gregorian, UTC), `clamped` (29 February is the 28th in a year without one), `months_before` (the retention cutoff), `stamp` and `iso_instant` (text). |
| `src/timeline.rs` | The timeline projection: classify by type and parent (`TimelineKind`), fold per actor, kind and parent while each event is less than an hour after the entry's first, posts as entries of their own with their photos, comments and `reactions_on`; `title_of` an object in one line. Read off the rows as they are, so it is the same on every device; a value names its author and not its last editor, so `todo_ticked` has no actor. |
| `src/calendar.rs` | The calendar: events and member birthdays over a `Range` said as days (for all-day entries) and as instants (for timed ones), `yearly` expanded per year with a stable `key` per occurrence. An all-day event's `starts` and `ends` are midnight UTC of its first and last day, both inclusive. |
| `src/money.rs` | `shares` of an expense (largest remainder, ties to the lower user id), balances per pool and currency, `settle_up` (whoever owes most pays whoever is owed most), `archivable`; `split_expense` is exported free, for a form. |
| `src/polls.rs` | `tally`: one rule for `choice` and `dates` (an unanswered option is a no; one yes per vote unless `multi`; `leading` by yes then maybe; `closed` by the device's clock). |
| `src/unread.rs` | Unread counts per `GroupSection` against `Seen`, this device's markers (a seq per section, and the seqs of its own accepted writes above them), kept under `u/<group>` and never synced. |
| `src/export.rs`, `src/zip.rs` | The export bundle: a ZIP written by hand (stored, UTF-8 names, ZIP64 past 65 535 files; `read_stored` reads one back for the tests) with `README.txt`, `index.html`, and per group a page to read, `data.json` (format `deappje-export` version 1) and `media/`. The layout and `data.json` are documented at the top of `export.rs` and in the bundle's own README; change them with a new `FORMAT_VERSION`. |
| `src/pairing.rs` | `PairingCode` (`deappje://pair/<device id>/<SHA-256 of its public key>`: text, parse, the fingerprint it shows, whether a key matches) and `PairingError`, the scan's own error type. |
| `src/wasm.rs` | The browser's bindings (wasm32 only): `Core`, `SoftwareDeviceKey` and `ModelServer` as wasm-bindgen classes, every facade method a Promise under its camelCase name, `splitExpense` free, the seams as duck-typed JS objects, a `typescript_custom_section` declaring the records, `ObjectBody` as a discriminated union, `CoreError` (`kind`, `code`) and `PairingError`. The derivations' records cross through serde with the core's field names; their enums are snake_case strings (`"photo_added"`, `"chat"`). `frontend/react` copies the glue into `src/wasm/`. |
| `src/harness/` | `RelayModel` (`relay`'s handlers and sweeps rule for rule in memory with a movable clock, membership and the wake-ups `device` would push), `DevicesModel` (`device`'s key handlers: registration, requests, fulfilment, publishing with the one-publisher rule, a hostile `swap_public_key` for the pin tests) and `ModelServer` (the whole server behind the `Transport` seam: Connect over both models and a group model, the session from the token header, Kratos's whoami, a bucket for the presigned URLs; AddMember, DeleteGroup, DeleteAccount and RemoveDevice as the handlers answer them, the group purge and the account purge done at once instead of over passes); `block_on` for futures that never wait. Public so the shells' tests can drive them: `ModelServer` is a UniFFI object and a `Transport` (`ModelServer.open(baseUrl, seed)`, `signIn(token, userId)`, `hasBlob`, `advance(ms)`, `sweep()`, `setOutage`), so a Swift or Kotlin test opens a `Core` over it with `setSessionToken` in place of a login. |

## Wake-ups

A push is a hurry-up, never a message: every reason maps to a `Core` call
the shell makes anyway on the foreground and on a timer, and the browser,
which gets no push, makes only then. The payload is a string map with
`reason` and ids (`nanoservices/device/src/push.rs`).

| reason | the shell calls |
|---|---|
| `head`, `keys`, `rotate`, `history` | `sync` |
| `key_request` | `pending_key_requests`, and shows the approval |
| `history_ready` | `history_ready(request_id, through_seq, complete)`, then `sync` |

A dropped push loses nothing: `sync` fetches wrapped keys first, reads
every history request of its own, serves others', and pulls every held
group; `pending_key_requests` is the approver's list, which the shell asks
for on every foreground since no sync lists it.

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
  compiling: `PairingError` is the scan's own. A record may grow a field
  (`SyncReport` did) as long as no shell constructs it.
- **A name the bindings export is a name in every shell's namespace.** The
  iOS shell imports the bindings beside SwiftUI: a record called `Section`
  would make every `Section { }` in a view ambiguous, which is why the
  unread sections are `GroupSection`. Check a new name against SwiftUI,
  Foundation and Compose before exporting it.

## What the device keeps

Everything goes through the `Storage` seam under a prefix: `g/<group>/s`,
`g/<group>/o/<object>` and `g/<group>/p/<object>` (the store: state, rows,
outbox), `k/<group>/<key id>` (group keys), `p/<device>` (pinned public
keys), `t/<group>` (a subgroup's parent, as the server last said, so a
subgroup's activity shows in its parent's timeline offline), `u/<group>`
(what this device has seen: the unread markers). Forgetting a group
(`leave_group`, `delete_group`, `forget_group`, the removal of this device,
`delete_account`) removes its rows, keys, parent and markers. Nothing under `t/` and `u/` ever leaves the
device.

## Adding a field or a type

A field: add it to the `message!` body with the next number, bump that
type's `SCHEMA_VERSION`, never reuse a number. A type: a new number in its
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
  on a push of that one write alone (a value over a megabyte, an id that
  is another group's). A batch refused with either goes again one write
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
- **Subgroup trust is parent trust** (`02-device.md`): a holder fulfilling
  a subgroup's key request from a device that holds the parent's key
  without a tap, and `add_member` publishing the subgroup's keys for the
  new member's devices at once. Today the added member's devices ask and
  a holder approves, like any request.
- **A `DeviceKey` that can wait** (a non-extractable WebCrypto key) and the
  core in a Web Worker; `frontend/react/README.md` says why.
