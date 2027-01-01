# Testing

## Unit tests (per nanoservice crate)

- `group`: invite acceptance rules, subgroup subset rule, last-admin rule.
- `device`: rotation batch acceptance, member checks on wrap.
- `relay`: the CAS-on-seq matrix, eviction floor arithmetic, response shaping for pull.
- `storage`: key parsing, quota and slot cap at the boundary.

## `effecttest` audits (one per adapter, in each nanoservice's `tests/effects_audit.rs`)

| Nanoservice | Adapter | Simulator models |
|---|---|---|
| device | apns.send_apns | accepted, rejected token (410), transport failure, ack loss |
| device | fcm.send_fcm | accepted, `UNREGISTERED`, transport failure, ack loss |
| storage | object_storage.delete_object | present, absent, transport failure, ack loss |
| group | kratos.delete_identity | present, absent (404), transport failure, ack loss |

All four are `idempotent`, so the audit proves a re-send after ack loss converges and that a
definitive rejection is classified as such.

## Integration suites (`basable-testkit`, testcontainers Postgres, one database per test)

- **Membership cascade**: parent removal removes subgroup memberships atomically; concurrent
  single-use invite.
- **Viewer**: a viewer pulls, acks and downloads, and is refused on push, on claiming or
  answering a history request (2027-01-01) and on approving another user's device;
  promotion to member lifts the refusals without a key change.
- **Sequence integrity**: N tasks push to one group concurrently; the resulting `seq` set is
  `1..=N` with no gaps; a reader polling during the run never observes a seq it later misses.
- **Delete semantics**: a parent and its children in one batch take consecutive seqs; a delete
  and an edit racing on one object leave exactly one of them accepted and the other holding the
  current row; a stale holder's edit or re-creation of a deleted object conflicts while the
  tombstone is here, and a device that is not a holder is refused as `behind_floor`; the
  **holder invariant** under random interleavings of push, delete, pull, ack and both evictions
  across N devices (every holder has applied every row the server evicted, every row the ack
  rule removed was at or below every device's ack, and no holder holds a live copy of an object
  whose tombstone is gone); the age rule evicts a device below the floor that has not acked for
  672 hours and leaves one that is catching up; a backwards ack is refused and 0 resets the
  row; an edit evicted while a device was offline is never replaced silently; a batch of
  creates from a non-holder is refused like any other, so a new member posts only after its
  history has arrived and its ack has reached the floor; a device that falls behind starts over
  and ends with no object that was deleted while it was away.
- **History**: a joining device acks 0, pulls the window, asks for everything up to the floor,
  pages and acks the restored rows as they land, following its request through the relay with or
  without the wake-up, and acks the head; its ack 0 pins the minimum
  so nothing is evicted by ack from under it, and the restored rows go as it acks past them;
  two simulated holders claim and exactly one wins; it pushes the rows back oldest first,
  tombstones included; they land at their original seqs, the head does not move, an id with a
  current row is skipped, a push without the claim is refused, a claim from a non-holder is
  refused; a request from a group with no other holder is answered `unfillable` without a row;
  `complete` fulfils the request once and a later push for it is refused; a claimer that stops
  is taken over after 5 minutes and the take-over re-push restores only what is missing; the
  joiner ends with the same rows as the holder; a restored row the requester never acks is
  evicted 672 hours after the re-insert and no earlier.
- **Key lifecycle**: register two devices, request keys, fulfil, remove member, rotation batch,
  `GetWrappedKeys` returns both key ids for a surviving device and nothing for the removed one.
- **Files**: against the bucket simulator: presign, upload, confirm, download; a key outside the
  caller's group prefix is refused; an expired file answers `gone`, a request for the object
  wakes the holders, a re-upload to the same key makes the download work again; `ObjectDeleted`
  removes every slot of the object; purge empties the group prefix over several passes.
- **Cross-nanoservice**: `ObjectDeleted` for an object with no files is a no-op; `GroupHeadAdvanced`
  fan-out excludes the writer device; `DeviceLeftGroup` unblocks a group's gc.
- **Group purge**: a parent with a subgroup, objects, files and keys; after deletion every table
  in every nanoservice holds nothing for either group, the bucket simulator holds no keys, the
  purge objects are gone, and a member check answers "not a member" from the first commit on.
  A `PurgeResult` dropped once is retried and the end state is the same.
- **Account purge**: sole admin of one group, sole member of another, member of a third; ends with
  a promoted admin, a group purge, a rotation push, no device rows, one identity deletion.
- **Device trust**: a device row inserted directly into the table (simulating a hostile server)
  appears in no `ListDevices` answer and receives no wrapped key through a rotation.
- **Quota**: an upload that would cross the group's 168-hour cap is refused and one that lands
  exactly on it is accepted; counters older than 168 hours stop counting.

## Client core conformance (`core/` crate, in this repository)

The Rust client core carries vectors for schema upgrades (an old reader on a newer object shows
it and refuses to write it), the keyring (wrap/unwrap round trips), the rebase loop (two devices
editing different fields of one object offline both keep their edits; the same field goes to the
later push; a tombstone returned during a retry ends the edit; an invalid rebase result is
shown, not pushed), notes
(two devices typing offline produce two `note_update` children that combine to the same text in
either order), the derivations (each a pure function with vectors of its own: the timeline's
folding, the calendar's yearly expansion, shares to the minor unit, settle up, tallies, unread
markers, the export archive, the pairing code; and F70-F79 below through the whole facade), the
outbox's ends (a write the relay refuses for good is refused alone and named, a viewer's whole
outbox with it, a derived delete without a word; a delete made offline survives a start-over;
and F18, F19, F36-F39, F44, F51-F55 below through the whole facade,
`core/src/facade/followup_tests.rs`), the cascade (deleting a parent batches the children the device holds; a child of
a tombstoned parent that arrives later is dead and gets tombstoned), the
invite tag, and a simulated multi-device sync harness that drives random
push/pull/ack/offline interleavings, with eviction and a simulated holder serving history,
against an in-memory model of `relay`'s contract and asserts that every device ends with the
same rows. These
run in the same Bazel test target as the server suites; the wasm build of the crate is a build
target the web client depends on, so a core that does not compile to wasm fails CI. The server-side contract those vectors assume is this plan's `02-relay.md`.

## App shells (`ios/`, `android/`, behind `--//:apps`)

The shells hold no logic the core does not, so their tests are about the binding and the
rendering. Kotlin tests are `kt_jvm_test`s against the generated bindings with the host build of
the core on the JNA library path, so a Kotlin call that no longer matches the core's exported
interface fails on the Linux runner before any emulator exists. Swift tests are `ios_unit_test`s
on the simulator against the same bindings. Each shell has one end-to-end test that signs in
against a fake Kratos, pairs, pushes an object and sees it rendered, driven through the core's
in-memory relay model from the conformance harness. Both run only in `apps.yaml`
(`05-deployment.md`), never in the server's `//...`.

## Feature suites (every shell, the same scenarios)

Each shell carries the feature suite below, written once per platform (Kotlin `kt_jvm_test`,
Swift `ios_unit_test`, TypeScript vitest) against the shell's own client code over the core's
in-memory `ModelServer` (`core/AGENTS.md`), with memory-backed seams and nothing mocked in the
core. The scenarios are the same on every platform, numbered so a gap is visible: a feature the
core has and a shell does not test is a missing `Fnn`. A shell adds a scenario here before it
adds the test, so the three stay one suite. Device A is the first user's phone, A2 the same
user's second device, B another user's device; "sign in" is `modelServer.signIn(token, user)`,
`setSessionToken(token)`, `restoreSession`; "sync" is `sync()`; a step that needs the other
device to see something syncs it first.

**Session and device**
- F01 sign in: `restoreSession` yields the identity; without a token, none.
- F02 register: `registerDevice` twice is one device; `deviceId` and `fingerprint` are stable.
- F03 reopen: a second client over the same storage and secrets has the same device id, keys
  and rows, and `listObjects` matches before and after.
- F04 logout: after `logout`, `restoreSession` yields none and a write fails `not_signed_in`.
- F05 outage: with `setOutage(true)` a `sync` fails with kind `api` / code `unavailable`, the
  store is unchanged, the outbox keeps the write; `setOutage(false)` and the next sync lands it.
- F18 parts of the server down: `setOutage` stops the relay and the device service, which is
  what stops a sync; `setOutageOf(part, true)` takes one of `group`, `relay`, `device`,
  `storage`, `bucket`, `kratos` down by itself and `setOffline(true)` leaves no request
  answered at all. With `storage` or `bucket` down `uploadFile` and `downloadFile` fail
  `unavailable` and nothing reaches the bucket (a file that is there is never told
  `not_found`; one that never was is); with `group` down `listGroups`, `listMembers` and
  `sync` fail `unavailable` and what the device holds is still read; with `relay` down a
  sync answers with the group in `failed`; with `kratos` down `restoreSession` fails and the
  session is not ended; offline every one of them fails and the outbox keeps its write. Each
  comes back, and the next sync lands the write.
- F19 as last heard: `knownGroups()` and `knownMembers(group)` answer what `listGroups` and
  `listMembers` answer, with `fresh` true. With the server unreachable (offline, or `group`
  down) they answer the same groups (role, parent, `holds_keys`, `phase`) and members with
  `fresh` false, also after a restart, while `listGroups` and `listMembers` fail as before;
  a viewer's write is refused `forbidden` with or without a network. A role changed while
  the device could not hear is as last heard until the next fresh answer. `knownMembers` of
  a group whose members the device never listed fails `unavailable`. A refusal is an answer:
  removed from the group, `knownMembers` fails `permission_denied` and `knownGroups` lacks
  it, from memory too; leaving or forgetting a group forgets what was heard of it.
- F52 offline start: `knownSession()` answers the identity with `fresh` true. A client
  reopened without a network has no `userId` and `restoreSession` fails; `knownSession()`
  answers the same identity with `fresh` false, `userId` is known, `knownGroups` lists the
  groups, a write goes into the outbox and `sync` fails `unavailable`; back online the same
  call is fresh and the write lands. With `kratos` down the same. A server that answers "not
  signed in" (`modelServer.signOut(token)`) yields none, forgets the token and the identity,
  and nobody is remembered after, offline either. A session the server never answered for
  (another token) is nobody offline; `logout` forgets.

**Groups and membership**
- F06 create: `createGroup` makes the group, its profile singleton (`groupProfileId`), the
  creator an admin holding key 1; `listGroups` shows it with `holds_keys`.
- F07 join by invite: A `createInvite`, B `join(link)`; A's `pendingKeyRequests` shows B with
  `invite_verified` true, `needs_pairing` false and B's fingerprint; A approves with what the
  screen showed (`approveKeyRequest(request, device, fingerprint, invite_verified)`); B syncs,
  `keys_received`, reads A's post. Another fingerprint than the request carries is refused
  `changed`, and a second approval `gone` (2027-01-01).
- F08 roles: a viewer's `createObject` is refused with `forbidden` before anything enters the
  outbox (the core knows the caller's role from `listGroups`, `GroupView.role`); after
  `setMemberRole(member)` and a sync the same write lands.
- F09 removal and rotation: A `removeMember(B)`, `rotateKeys`; a post A writes after is not in
  B's `listObjects` after B syncs (B's sync reports the group gone or no key); A2 receives the
  new generation.
- F10 leave: B `leaveGroup`; `listGroups` on B lacks it; `listMembers` on A lacks B.
- F11 members: `listMembers` carries every member with role and joined time, in a stable order.
- F12 profile: two admins edit different fields of the group profile offline; both edits
  survive the sync (field-level rebase); the same field goes to the later push.
- F51 subgroup trust is parent trust (as of 2027-01-01, when the answer without a person
  went): A makes a subgroup and `addMember`s B; B's device, which holds the parent's key,
  holds the subgroup's at its next sync with no request and no approval (`pendingKeyRequests`
  on A stays empty), the wrap sealed under the parent's key. B's second device, which joins
  the parent later, asks for the keys of both, and no sync answers either. The parent's
  request `needs_pairing` (a tap is refused `needs_pairing`); the subgroup's is approved by a
  tap, and the device still holds nothing, because its wrap is sealed under the parent's key
  (its sync says `NoKey` for the subgroup); paired into the parent by its code, it opens
  both. C, added by B (whose device did not mint the subgroup's key), asks, A's
  `pendingKeyRequests` lists the request and answers nothing, and a tap hands it over. A
  viewer of the subgroup answers nobody else's device (`failed`, `permission_denied`). After
  a rotation in the subgroup `addMember` publishes nothing (no device is left with one
  generation of two): the device asks, a holder's person approves, every generation goes
  out, and it reads what was written under each.
- F53 rotation after a member is gone: C `leaveGroup`s; no screen rotates. The next holder to
  `sync` reports the group in `keys_rotated`, once; what it writes after is under the next
  key generation; the other holder's sync has `keys_received` for the group and rotates
  nothing. After the next departure whoever syncs first rotates and the other does not. An
  admin's `removeMember` followed by `rotateKeys` is one rotation; `removeDevice` of one's
  own device brings one, at the next sync of a holder that saw it hold the key (2027-01-01:
  the device that went still has every key it held), and the server pushes `rotate` for it;
  a joiner brings none; the device knows across a restart who was there under the latest
  key.

**A server that lies** (2027-01-01; the core's own suite, `core/src/facade/hostile_tests.rs`,
over the models' hostile calls: `plant_device`, `plant_wrap`, `plant_request`,
`swap_request_device`, `swap_public_key`, `wraps_for`, `lie_parent`, `hide_member`. They are
not in the bindings, so a shell tests the refusals on their wording.)
- F100 a made-up parent: the server names a parent for a group A holds (another group, the
  group itself), makes up a request from a device of its own and lists that device among the
  "parent's" holders. No `sync` and no `pendingKeyRequests` answers it, it is listed with
  `needs_pairing`, a tap is refused, and nothing is wrapped. In a real subgroup the server's
  device, listed as a member's on the parent, is wrapped for by `addMember` and by a tap, and
  opens neither wrap.
- F101 the tap: between the list and the tap the server puts its own device, or another key,
  under the request's id: `changed`, nothing wrapped, the request still open. Another verdict
  of the invite or another fingerprint than shown is `changed` too; an unknown request
  `gone`; an outage `failed`. As shown, it goes, sealed under the invite's secret.
- F102 a staged generation: the server seals a key of its own as generation 2 for every
  holder from a device it made up, in every form it can make (the first format, and each
  binding under secrets it guesses): no holder takes it, none pins that device, and both go
  on writing under generation 1. It leaves a member out of `ListMembers` and adds its device
  to `ListDevices`: the rotation it provoked wraps for that device, which cannot open it.
- F103 a first key: the server answers a joiner's request itself, and the request of a device
  that shows a pairing code: neither takes the key, the joiner's sync says `NoKey` and it
  writes nothing. A code with the right key hash and another secret approves, and the device
  takes none of what was wrapped.
- F104 before the second format: a store with keys, pins and no `v` record is opened, reads
  what it held, and takes a first-format wrap of a generation it had not fetched from a
  device it had pinned; the same from a device the server names now is refused, and a new
  store vouches for nobody.
- F105 the rotation: C mints generation 2 and is removed before anyone syncs: the next holder
  to sync receives it and rotates, the other receives both and mints none. A member who
  leaves after a generation was minted, before a holder that did not mint it has synced:
  that holder rotates. C takes the next two key ids with wraps that are no key, and D leaves:
  the sync reports the rotation refused (`failed_precondition`) at every sync, names no
  rotation, `rotateKeys` fails, writes stay under generation 1; once C is removed the
  rotation goes through.
- F106 history: a viewer's sync serves no history request and fails nothing, the request
  stays for a holder that writes. A new device whose only other holder is a viewer's does
  not wait on a request nobody may answer: it holds the group from the window and writes.
- F107 a generation that gave way: C publishes generation 2 for A only and is removed; B,
  which never had it, rotates and the server lets B's take the id; A takes the new key at its
  next sync, mints nothing, still reads what it wrote under the first (after a restart too),
  and the two read each other again.
- F108 a file the bucket holds: an attached file whose bytes are in the bucket already is
  uploaded at the next sync and its write goes; another file under the key refuses the
  write (`writes_refused`); a second `uploadFile` into a slot is `already_exists`.

**A second device, history and the window**
- F13 own device: A2 signs in as A's user, registers, syncs; A's `pendingKeyRequests` shows it
  with `invite_verified` absent (no invite), `needs_pairing` true and its fingerprint. A tap
  is refused `needs_pairing` and hands over nothing (2027-01-01: nothing is shared with it
  that its keys could be sealed under); A approves it by its pairing code
  (`approvePairing(pairingCode())`); A2 holds every row.
- F14 catch-up after eviction: A posts, every device syncs, `advance(window + 1h)` and `sweep`
  empty the server; B joins; A syncs (serves history); B becomes a holder with every post.
- F15 no wake-up: the same with no `historyReady` call at all: B's next sync completes.
- F16 joiners together: B and C join within the grace; one `sync` of A serves both
  (`SyncReport.history_served` is 1); both hold everything.
- F17 start over: B edits offline, `advance(window + 1h)`, `sweep`; B's sync reports
  `started_over`, then B catches up and its offline edit lands rebased (or is dropped with
  `EditDropped` when the object was deleted meanwhile).

**Object types** (one scenario per type, each: create, `readObject`, `listObjects` by type,
edit where the strategy allows, delete, and the other device sees each step)
- F20 post: text; another member's `editObject` is refused with `forbidden` (only the author's
  devices edit; others add children); a comment and a photo under it go with its delete
  (cascade).
- F21 comment: under a post, a photo, a venue; `parent_id` kept; deleted with the parent.
- F22 reaction: `createObject` derives the id UUIDv5(parent, user); a second `createObject` by
  the same user edits the same object (one reaction per user per target); two users' reactions
  are two objects.
- F23 photo: `uploadFile` of bytes under slot `full` (`hasBlob` true for the derived key),
  thumbnail bytes in the value, `downloadFile` round trip on the other device; the file is gone
  from the bucket once the photo's tombstone is pushed (`storage` on `ObjectDeleted`, which the
  in-memory server models).
- F24 album: title and cover; photos as children; cover change by another member is a rebase.
- F25 todo list and items: `pos` ordering; two devices tick and untick the same item offline,
  later push wins; a move (`pos` edit) never duplicates.
- F26 note: `saveNote` on two devices offline with different insertions, `readNote` on both
  gives the same text; a title edit is a rebase; the note's delete cascades to its updates.
- F27 expense pool, expense, settlement: the general pool singleton (`generalPoolId`, created
  again = edited); an expense with participants (`equal`, `weights`, `exact`), edited by two
  devices (one the amount, one a participant) with both kept; a settlement is append-only (edit
  refused with `forbidden`, delete allowed); a ticket kind expense.
- F28 ticket share: holder and status; a transfer edits holder; its file through `uploadFile`.
- F29 event: start and end; an edit that crosses them is reported `invalid` and not pushed;
  `yearly`.
- F30 poll and vote: a `choice` and a `dates` poll; `createObject` derives a vote's id
  UUIDv5(poll, user) and a second one edits it; an option edit by the author never fights a
  vote.
- F31 message: a thread (`reply_to`), photos as children, edit, delete.
- F32 venue: fields and a comment and reaction under it.
- F33 member profile: display name, birthday; the singleton id (`memberProfileId`); another
  member's edit is refused with `forbidden`.
- F34 invite secret: created by `createInvite`, readable by every holder; an edit is refused
  with `forbidden` (append-only).
- F35 unknown field: an object written with a newer schema version is shown and not rewritten.
  The core's conformance vectors cover this; a shell skips it until the in-memory server can
  hand out a newer version.
- F36 files: a viewer's `uploadFile` is refused `forbidden` and nothing reaches the bucket; a
  member's lands and the viewer downloads it; promoted, the same upload goes. A slot that is
  not `full` or `file`, a file over the slot's 25 MiB and a stranger's upload or download
  are refused as the storage service refuses them (`invalid_argument`,
  `permission_denied`). The reference `uploadFile` answers has an empty `name` and
  `media_type`; set by the shell before it goes into the object, the other device reads
  both; a name that is a path and a media type that is not printable ASCII are `invalid`.
- F37 expired file: `advance` 28 days and `expireFiles()`; `downloadFile` fails `not_found`.
  B `requestFile(group, object)` answers true, and again true without a second request on
  the server. A's `sync` names the object and its file in `files_wanted` and serves no
  history; `supplyFile` with other bytes fails `crypto`, with the file's bytes answers true
  and the bucket has the file again; a second `supplyFile` answers false and sends nothing.
  B's next `sync` has the object in `files_answered` with `restored` true, once, and the same
  reference downloads. A viewer supplies nothing (2027-01-01: the relay takes an answer only
  from a role that writes): its sync names no file in `files_wanted`, `supplyFile` is
  `forbidden`, and the request stands until a member answers it; it survives the requester's
  restart.
  An object that names no file is `invalid`, one not held or never pushed `unknown`. With
  nobody answering, `advance` past the window and `sweep()`: the requester's sync answers
  `restored` false. In a group no other device holds `requestFile` answers false.
- F38 note session: B `openNote` (the text, a `session_id`); A saves another line and both
  sync, so B holds A's update under its open editor. `saveNoteSession(session, text)` with
  B's typed text keeps both changes: `saved` true, `merged` true, `text` what the editor
  shows now (`saveNote` with the same text would have deleted A's line). Continuing from
  the answered session adds only what was typed since; a save with nothing new has `saved`
  false. A second save from the session a first save was made from (the person typed on
  while it ran) writes nothing twice. Two sessions open offline merge like F26. A closed or
  unknown session is `invalid`, a viewer's save `forbidden`, a note that is gone `unknown`.
- F39 one section's objects: `listObjectsOf(group, ["Post"])` is the posts,
  `(["Post", "Album"])` both, `(["Photo"], album)` the album's photos, `([], post)`
  everything under the post, `([])` what `listObjects` answers; the same views, the same on
  both devices. A pending write is listed with `pending`; a deleted object and what went
  with it are not. A name that is no type is `invalid`.
- F54 the general pool: `ensureGeneralPool(group)` on two devices before either synced; after
  both sync there is one pool at `generalPoolId` titled "General" and nothing pending.
  Called again it writes nothing; a pool renamed meanwhile keeps its name. A viewer is
  answered the id of a pool that exists and refused `forbidden` where there is none.
- F55 a file attached offline: without a network `uploadFile` fails `unavailable`;
  `attachFile` answers a reference, the object edited with it shows `pending`, and
  `downloadFile` answers the bytes from the device, also after a restart. Back online one
  `sync` has `files_uploaded` 1, the bucket has the file, the photo is pushed and the other
  device downloads it. With `bucket` down the file waits: the sync lists the file in
  `failed`, the photo that names it and a comment under it stay pending and off the server,
  a post written beside them lands; with the bucket back the next sync sends all three. A
  sync between `attachFile` and the edit that names the file neither uploads nor drops it.
  A file over the slot's cap refuses the write that names it (`writes_refused`). An object
  deleted before its file went takes the file along; `uploadFile` to the same slot replaces
  what waited; a viewer's `attachFile` is `forbidden`.

**Conflicts**
- F40 different fields: two devices edit different fields of one object offline; both kept.
- F41 same field: the later push wins; the loser's local view updates on its next sync.
- F42 edit vs delete: an edit against a tombstone is dropped and reported
  (`SyncReport.edits_dropped` names the object).
- F43 invalid rebase: a rebase result that fails validation is parked and reported
  (`invalid` in the `SyncReport`), never pushed; fixing the object clears it.
- F44 refused for good: B, a member, writes offline a new post, an edit of a list and a
  delete of its own post (with the comment under it); A makes B a viewer. B's `sync` does
  not fail: `writes_refused` names each object with its `write` (`create`, `edit`,
  `delete`), the server's `reason` and, for the create and the edit, the `body` that did not
  go; nothing is pending; the new post is gone, the list has the server's title, the
  deleted post and its comment are back; what B holds is what the server has. The next sync
  refuses nothing, A's later post arrives, and a new write is refused `forbidden` before the
  outbox. An outage is no refusal: the write stays and the next sync lands it. A restart
  between the write and the refusal changes nothing.

**Wake-ups (the shell's dispatcher, a unit test; the phones only, the browser gets no push)**
- F50 reasons `head`, `keys`, `rotate`, `history` call `sync`; `key_request` refreshes the
  pending list; `history_ready` calls `historyReady(requestId, throughSeq, complete)` then
  `sync`; an unknown reason is ignored; a malformed payload is ignored and logged.

**The map** (`08-map.md`; F90-F93 are the core's, over a tile bucket the in-memory server
grows: a manifest and cells a test makes from a few fixture tiles)
- F90 look to style: `mapStyle(look)` for the default look has a layer per border level;
  switching a level off hides it; a border width and a colour land in that layer's paint;
  the same look gives the same document on every platform (a conformance vector).
- F91 cells: `mapCells(group)` is the cells under the group's venues that have a place, each
  once; a venue without one adds none.
- F92 coverage: a cell the manifest lists comes with its size and hash; one it does not is
  reported not covered.
- F93 tiles: `mapTile` answers `world`'s tiles below the cell zoom, a cell's tile once the
  cell is on the device and matches the manifest's hash, and nothing otherwise; a cell
  whose bytes do not match is refused and said so.
- F94 fetching (a phone, with a memory downloader): opening Places fetches the missing
  cells of the group's venues once, showing their size first; with wifi-only on, a metered
  network holds the fetch; a cell on the device is not fetched again; a new build is.
- F95 pins and places: venues with a place are pins, and selecting one opens the venue; a
  venue without one is in the list only; a long press sets a venue's place; "here" takes it
  from the position seam.
- F96 the look: a changed colour, border width or border switch gives the map a new style
  and holds after the app is opened again.
- F97 nobody else: the style and the shell's map configuration name no host but the tile
  address (a test lists every URL in both).
- F98 live location (the core): `shareLocation(group, until)` and a first `locationFix` write
  the member's `location`, pushed `quiet` (the model server wakes nobody for it); a fix
  within a minute of the last write, or less than 50 metres from it, writes nothing; one
  after both does; another member's edit is refused with `forbidden`; `stopSharing`, or a
  fix after `until`, deletes it; `liveLocations` never answers one past its `until`; a
  device that syncs an hour past it deletes it; it is in no timeline, unread count or export.
- F99 live location (a phone, with a memory position seam): sharing for a set time shows
  the notice with its end and a stop; the fixes reach the core while it runs and stop with
  it; the other members' positions are pins with their age, and one past its end is gone.
  Passes on Android and on iOS (2026-12-24) with the positions as text on the members
  screen, who, how old and until when, until the map brings the pins.

**Screens** (where the shell has the screen; rendered against a client over `ModelServer`)
- F60 sign-in shows the one button and, signed in, the groups list.
- F61 groups: create shows the new group; join by link shows the group without keys and the
  waiting state.
- F62 approvals: a pending request shows the fingerprint and whether the invite vouches for
  it; approving removes it. A device of one's own, which no invite vouches for, is listed
  with its fingerprint and offers no tap (or a tap that says to pair it); its pairing code
  approves it.
- F63 timeline: posts newest first; compose adds one; edit and delete on own posts only.
- F64 sync indicator: an outage shows the offline state and clears when the server is back.
- F65 sections: a group's screen offers Timeline, Chat, Photos, Lists, Notes, Calendar, Polls,
  Money, Map in that order (`07-shells.md`); each opens its list.
- F66 timeline, rich: a post with a photo shows the thumbnail; a comment and a reaction show
  under it; another member's post offers no edit or delete.
- F67 chat: messages oldest first; a reply shows its parent's excerpt; edit and delete on own
  messages only.
- F68 photos: albums with their covers; a photo added to an album shows in it; setting the
  cover changes the album's tile.
- F69 lists: a todo list's items in `pos` order; a tick toggles; a reorder holds after a sync.
- F80 notes: the notes by title; an edit saved on one device and another on a second merge
  after both sync.
- F81 calendar: events by date; a form whose end is before its start is refused before
  anything is written.
- F82 polls: a choice poll and a dates poll; voting shows one's own answer; voting again
  changes it and adds none.
- F83 money: the pools with the general pool first; an expense in each split (`equal`,
  `weights`, `exact`); a settlement; an edit of a settlement is not offered.
- F84 map, the list: the group's recommendations (venues) by category; adding one shows it; a
  comment and a reaction under it.
- F85 members: the members with roles; an admin changes a role, and removes a member, after
  which the keys are rotated; a member edits only their own profile; leaving removes the
  group from the list.
- F86 invite: creating an invite shows the link and a QR that decodes to it.
- F87 settings: editing the group's name and retention shows after a sync on the other
  device; the device page shows the fingerprint and a QR; sign out returns to sign-in. In
  the browser signing out is Kratos ending the cookie's session (a model of Kratos's logout
  flow and logout in the test): with the sign-in service out of reach, or answering 503, the
  page says signing out did not work, the person is still signed in and nothing left the
  page; once it answers, the session is over by the flow's token, then the core's, and the
  page is loaded again from `/`. A browser that is not remembered is still a device while
  Kratos is out of reach (F78), and a deleted account's session is ended with it, or said to
  be left (F79).
- F88 media: picking an image makes a photo whose thumbnail is at most 64 KiB and whose
  `full` slot holds the image resized to the upload quality (the resize is a unit test over
  a fixed image; the picker itself is the platform's and is not driven).
- F89 second pass: scanning a device's QR approves its request; export hands the core's
  bundle to the share sheet or a download; the calendar mirror writes the derived calendar to
  a calendar seam (a memory calendar in the test) and removes what left it; the browser's
  `.ics` holds the same events.

**The browser's own** (the web client only, 2027-01-01: the cookie's session and "Remember
this browser" are its, so these have no number a phone could be missing; the remembered
browser is opened as the app opens one, over fake-indexeddb and `localStorage`)
- Remember, turned off while signed in: a post it had not sent reaches the other device, the
  browser is gone from `listDevices`, no IndexedDB database and nothing under `deappje.` in
  `localStorage` is left, a browser opened over it has another secret and an empty store, and
  the app is open again as a device in memory, saying what it did. With the server out of
  reach it erases all the same and says it is still listed.
- Sign out and forget: with the sign-in service out of reach nothing is undone or erased;
  once it answers the session is ended, the browser is gone from `listDevices` and nothing
  is left of it. Sign out alone keeps the device, its secret and its store; unticking
  Remember on the sign-in screen then erases them and says the device may still be listed.
- A deleted account leaves nothing in a remembered browser.
- Sealed at rest (the seams' unit tests and the client's): after a group is made and synced,
  no value in either database is plain bytes, none holds the group key or the device
  secret, and the sealing key cannot be exported, also as IndexedDB hands it back; the same
  browser reads everything back; a row under another name or another key does not open and
  is dropped; what an earlier version kept as plain bytes is read and sealed in place; a
  browser without its sealing key is a new device with an empty store and no device id.
- The page's policy (`policy.test.ts`): the Content-Security-Policy of `index.html` is the
  one written down, names no host but the two environments' private buckets and nothing
  unsafe; the page as built carries it before its script and stylesheet, has nothing inline
  and no address off the origin, and the bundle has no `eval`. That the app runs under it is
  looked at in a browser (`frontend/react/README.md`, "The page's policy").

**Derivations** (the core's, F70-F79, `07-shells.md`, "Order": what a screen shows that no
object holds comes from one call of the core, the same on every device; the core's own suite
carries each scenario over `ModelServer` in `core/src/facade/derived_tests.rs`, a shell tests
it once it shows it and asserts what the call answers, never a number of its own)
- F70 timeline: B puts a photo, a comment and a reaction under A's post and thirteen photos
  into an album, twelve within the hour and one more than an hour after the first;
  `timeline(group, kinds, offset, limit)` answers the same entries on A and B, newest first:
  `photo_added` with `count` 1, `photo_added` with `count` 12 (its `object_ids` newest first,
  `actor` B, `subject_id` the album, `subject_title` its title), the `post` (its `photo_ids`,
  `comment_ids` and `reactions`, `mine` only for who reacted) and `album_created`. `kinds`
  keeps only the kinds named, `offset` and `limit` page. A post in a subgroup shows in the
  parent's timeline with the subgroup's `group_id` on a device that holds both, not on one
  that does not, and still does after a restart without the server. A deleted album leaves no
  entry.
- F71 calendar: a timed event, an all-day event over four days (an all-day event's `starts`
  and `ends` are midnight UTC of its first day and of the day after its last), a yearly
  all-day event from 1950 and two member profiles with birthdays (one with a year, one on 29
  February without);
  `calendar(group, firstDay, lastDay, fromMs, toMs)` for November answers the same on A and
  B, by start: the birthday (`kind` `birthday`, `key` `<profile>@2026`, `years` the age), the
  event with its instants, the all-day one with `first_day` and `last_day`, the yearly
  occurrence with `years` 76. The 29 February falls on the 28th in 2027 and on the 29th in
  2028. A range whose instants run into the next UTC day does not get the all-day event that
  starts then (a reader west of UTC). A day that is no date, a range that runs backwards and
  instants that are not the days named are refused with `invalid`. An edit moves the entry on
  the other device, a delete takes it away.
- F72 balances: a pool with an `equal` expense of 100.01 for two (`expenseShares` gives the
  odd cent to the lower user id), a `weights` one 1:2 and an `exact` one; `splitExpense` of a
  form gives the same shares before anything is written and none for a form without
  participants. `poolBalances(group)` answers the same on A and B, the general pool first:
  per currency `total`, each `Balance` (`paid`, `share`, `sent`, `received`, `net`) and
  `settle_up`; `balances(group, pool)` is one of them. Recording the settlement it names makes
  the pool `settled` on both and `archivable`; the general pool is never `archivable`; an
  archived pool sorts last and a new expense in it makes it unsettled again.
- F73 poll tallies: a `choice` poll (options out of `pos` order in the value) and a `dates`
  poll; before a vote `pollTally(group, poll)` has no `leading`. After A and B vote, both get
  the same counts (`yes`, `maybe`, `no` sum to `voters` on every option), `mine` is each
  one's own answer, a tie names both options in `leading`, the dates poll leads by `yes`
  then `maybe`. Voting again changes the tally and not `voters`. `closed` follows the
  device's clock past `closes_at`.
- F74 unread: after joining, `unread(group)` is zero on both (history is not news). A posts
  and sends two messages: zero on A before and after its sync, `timeline` 1 and `chat` 2 on
  B, and `unreadCounts()` lists the group. `markSeen(group, "chat")` clears that section and
  holds after a restart; `markSeen(group)` clears the group. A comment under the post counts
  in `timeline`, a reaction does not count. B's todo item ticked by A is unread in `lists` on
  B and not on A; unticked by B it is unread on A. A's second device starts at zero after its
  catch-up and counts what comes after, whatever A's first device has seen. Leaving the group
  forgets the markers.
- F75 message retention: a message with a photo (its file uploaded), a comment and, seven
  months on, a reply in its thread; a day short of twelve months after it nothing happens; a
  day past, the first device to `sync` reports `retention_swept` with the group and 2
  messages, holds none of the four objects and nothing pending, the file is gone from the
  bucket, a post and a newer message stay; the other device's sync reports none and holds
  the same. With `message_retention_months` 0 nothing goes however old; set to 1 the next
  sync takes what is older. A viewer's sync deletes nothing and leaves nothing pending.
- F76 export: `exportGroup(group)` with the server unreachable answers `file_name`
  `deappje-<name>-<date>.zip`, `mime_type` `application/zip` and `bytes` that are a ZIP
  archive: `README.txt`, `index.html`, `<name>-<id>/index.html` (every section, members'
  names for ids, what a member wrote escaped, the tally and the balances), `data.json`
  (`format` `deappje-export`, `version` 1, every object but the invite's secret with its
  `type`, `parent_id`, `author`, times, `seq` and `fields`; a thumbnail as the path of its
  file, a file's key in hexadecimal; the note's text under `notes`) and `media/<object>.<ext>`
  with the bytes of the avatar and the thumbnail. The other device's `data.json` has the same
  objects. `exportAll()` holds every group the device has a key of, a subgroup named under its
  parent; a group it holds nothing of is refused with `no_key`.
- F77 pairing: A2 signs in and registers; `pairingCode()` is
  `deappje://pair/<device>/<hash>/<secret>`, the same at every call and after a restart, the
  secret the device's own; a code without a secret is `not_a_code`. The wraps a scan makes
  are bound to the code's secret. Scanned before A2 has synced, `approvePairing(text)` on A fails
  `no_request`. After A2's sync one scan approves its requests in both of A's groups and
  answers them (fingerprint as A2 shows it), A2's next sync has `keys_received` for both, a
  second scan fails `no_request`, and text that is no code fails `not_a_code`. With another
  public key under a third device's id on the server the scan fails `mismatch` with the
  fingerprint shown and the one offered, the requests stay pending and the device gets no
  key. With the server unreachable a good code fails as `api` / `unavailable`.
- F78 devices: `listDevices(group)` lists every holder with user, platform, fingerprint and
  `this_device`. Another user's `removeDevice` is refused `permission_denied`. A removes A2
  and is answered the group to rotate; after `rotateKeys` and a post, B reads it and A2's
  sync fails. A browser that removes itself answers no groups, holds no row and no key in its
  storage, is gone from `listDevices`, and after `logout` has no session.
- F79 deleting: `addMember` on a top-level group and for a user outside the parent fails
  `failed_precondition`, as `admin` `invalid_argument`, by a non-member `permission_denied`;
  a member of the parent added to a subgroup syncs and holds it, nobody approving (F51). `deleteGroup`
  by a member is refused; by the admin it empties `listGroups`, this device's storage, the
  server's log and keys of the group and its subgroup, and the bucket. B's next sync reports
  both in `groups_gone` with `deleted` true, once, and B still holds and can export them (a
  server's word deletes nothing on a device) until `forgetGroup(group)` empties its storage
  of them; `forgetGroup` of a group that is still B's is refused `forbidden`. A group B was
  removed from is reported with `deleted` false. `deleteAccount()` answers a purge id, leaves A signed out with
  nothing in its storage; on the server the group A was the only admin of has its earliest
  member as admin, the group A was alone in is gone, A is in no member list and holds no key,
  and the others, told to rotate, write on.

## CI gate

The scaffold's workflow: lint → Bazel build and test (every unit and integration suite above,
the core conformance vectors, the wasm build; testcontainers runs on `ubuntu-latest`) → image push → render `k8s/` → upload. A deploy to preview
or live happens only after every suite is green. `.basable/verify.sh` runs the same locally.
The apps have their own gate, `apps.yaml` (round 23): the Android job on Linux and the iOS job
on macOS run the shell suites above with `--//:apps`, and `buf breaking` there fails the build,
since a shipped app cannot be redeployed. Its result never gates a server deployment.
