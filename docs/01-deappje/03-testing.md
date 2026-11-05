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
- **Viewer**: a viewer pulls, acks, downloads, answers a history request and re-uploads a file
  it holds, and is refused on push and on approving another user's device;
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
markers, the export archive, the pairing code; and F70-F79 below through the whole facade), the cascade (deleting a parent batches the children the device holds; a child of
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

**Groups and membership**
- F06 create: `createGroup` makes the group, its profile singleton (`groupProfileId`), the
  creator an admin holding key 1; `listGroups` shows it with `holds_keys`.
- F07 join by invite: A `createInvite`, B `join(link)`; A's `pendingKeyRequests` shows B with
  `invite_verified` true and B's fingerprint; A approves; B syncs, `keys_received`, reads A's
  post.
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

**A second device, history and the window**
- F13 own device: A2 signs in as A's user, registers, syncs; A's `pendingKeyRequests` shows it
  with `invite_verified` absent (no invite) and its fingerprint; A approves; A2 holds every row.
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

**Conflicts**
- F40 different fields: two devices edit different fields of one object offline; both kept.
- F41 same field: the later push wins; the loser's local view updates on its next sync.
- F42 edit vs delete: an edit against a tombstone is dropped and reported
  (`SyncReport.edits_dropped` names the object).
- F43 invalid rebase: a rebase result that fails validation is parked and reported
  (`invalid` in the `SyncReport`), never pushed; fixing the object clears it.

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

**Screens** (where the shell has the screen; rendered against a client over `ModelServer`)
- F60 sign-in shows the one button and, signed in, the groups list.
- F61 groups: create shows the new group; join by link shows the group without keys and the
  waiting state.
- F62 approvals: a pending request shows the fingerprint and whether the invite vouches for
  it; approving removes it.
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
  device; the device page shows the fingerprint and a QR; sign out returns to sign-in.
- F88 media: picking an image makes a photo whose thumbnail is at most 64 KiB and whose
  `full` slot holds the image resized to the upload quality (the resize is a unit test over
  a fixed image; the picker itself is the platform's and is not driven).
- F89 second pass: scanning a device's QR approves its request; export hands the core's
  bundle to the share sheet or a download; the calendar mirror writes the derived calendar to
  a calendar seam (a memory calendar in the test) and removes what left it; the browser's
  `.ics` holds the same events.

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
  and `ends` are midnight UTC of its first and of its last day, both inclusive), a yearly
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
- F77 pairing: A2 signs in and registers; `pairingCode()` is `deappje://pair/<device>/<hash>`
  and the same at every call. Scanned before A2 has synced, `approvePairing(text)` on A fails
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
  a member of the parent added to a subgroup syncs, is approved and holds it. `deleteGroup`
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
