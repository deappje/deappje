# The shells: one screen map, and the order they are finished in

`01-architecture.md`, "The shells", says what a shell does that the core cannot. This
file says what the three shells (`frontend/react`, `android/`, `ios/`) show, in the same
shape on each, and the order the remaining work lands in (round 24, 2026-11-05). A
screen that exists on one shell and not on another is a missing `Fnn` in
`03-testing.md`, "Feature suites".

## The rule that keeps three shells one app

A shell renders what the core answers and does what only the platform can. It does not
derive: balances, poll tallies, the calendar with its birthdays, the timeline's
collapsed activity, unread counts, the export bundle and what a pairing QR says are the
core's, one implementation for every device. A shell that needs a number the core does
not give yet waits for the core; it never computes it itself.

## Screen map

The same names, the same order, on every shell. A phone shows a group's sections as a
scrolling bar under the group's title; the browser as a side list.

| Screen | Shows | Core calls |
|---|---|---|
| Sign in | the one button (F60) | `startLogin`, `finishLogin`, `restoreSession` |
| Groups | the groups, subgroups under their parent; create; join by a pasted or opened link; a group without keys in its waiting state (F61) | `listGroups`, `createGroup`, `join` |
| Group: Timeline | the group's activity newest first: posts with their photos, comments and reactions; compose text and photos; edit and delete on one's own (F63, F66) | objects 10, 11, 13, 14; the timeline projection |
| Group: Chat | messages oldest first, a reply with its parent's excerpt, photos, edit and delete on one's own (F67) | object 70 |
| Group: Photos | albums with covers; an album's photos; a photo full size with caption, comments, reactions; set the cover (F68) | objects 12, 11 |
| Group: Lists | todo lists; items in `pos` order with tick, assignee, due; reorder (F69) | objects 20, 21 |
| Group: Notes | notes by title; the editor (F80) | object 30, `readNote`, `saveNote` |
| Group: Calendar | events and member birthdays by date; create and edit; on a phone "Mirror into this phone's calendar", in the browser "Export .ics" (F81, F89) | object 50; the calendar derivation |
| Group: Polls | polls; a choice poll and a dates poll; one's vote; the tally (F82) | objects 60, 61; the tally derivation |
| Group: Money | pools, the general pool first; a pool's expenses and settlements, its balances, "settle up"; an expense with each split; a ticket with a share and file per person (F83) | objects 43, 40, 41, 42; the balance derivation |
| Group: Map | the group's recommendations (venues) by category with comments and reactions, as a list (F84) and as pins; who shares their position now, and sharing one's own for a set time; the map on the project's own tiles, picking a place, the look (`08-map.md`, F94-F99) | objects 80, 81; the map and location calls |
| Members | members with roles; an admin changes a role and removes a member (then rotates the keys); one's own profile; leave (F85) | `listMembers`, `setMemberRole`, `removeMember`, `rotateKeys`, `leaveGroup`, object 2 |
| Invite | role, expiry, uses; the link, its QR, the share sheet or copy (F86) | `createInvite` |
| Approvals | pending key requests with fingerprint and whether the invite vouches; approve, where the invite vouches or the request is a subgroup's; any other device by its code: on a phone, scan its QR, everywhere paste it (F62, F89) | `pendingKeyRequests`, `approveKeyRequest`, the pairing calls |
| Group settings | name, description, avatar, kind, message retention; upload quality for this group; export this group (F87, F89) | object 1; export |
| This device | fingerprint and its QR; upload quality default; export everything; sign out (F87) | `fingerprint`, `deviceId`, `logout`; export |

Media (F88) is not a screen: wherever a photo or a file is attached, the shell opens the
platform's picker or camera, resizes to the upload quality before the core encrypts,
makes the thumbnail (at most 64 KiB, fixed size) and hands both to the core.

## What every shell writes the same

A value one shell writes is read by the other two, so these are not a shell's to choose.
Set on 2026-11-06 from the three first passes, which had each chosen differently:

- **Upload quality**: `standard`, 1600 pixels on the longest edge (the default); `high`,
  2560; `original`, the file as picked. Standard and high are re-encoded as JPEG, which
  drops what the camera wrote into the file (where and when it was taken); original keeps
  the file whole, and the setting says so.
- **Thumbnail**: 320 pixels on the longest edge, JPEG, the quality lowered and then the
  size until it is within 64 KiB. An avatar is made the same way.
- **When a photo was taken** (`Photo.taken_at`): the picked file's EXIF `DateTimeOriginal`,
  read before the resize at every quality, at its `OffsetTimeOriginal` when it has one and
  in the device's time zone otherwise; unset when the file has none.
- **Days**: an all-day event's `starts` is midnight UTC of its first day and its `ends`
  midnight UTC of the day after its last (one day: `ends` is `starts` plus a day), which
  is how a calendar file and the phones' own calendars count. A todo's due date and an
  expense's date are that day's midnight UTC. A timed event is its two instants.
- **The general pool** is written on first use at `generalPoolId` with the title
  "General".
- **A reply** in the chat has its thread's first message as its parent and names the
  message it answers in `reply_to`. Deleting a thread's first message deletes its
  replies, and the screen says so first.
- **A ticket transfer** changes the share's holder and, when the old holder took part in
  the expense and the new one did not, swaps that participant on the expense.
- **A poll past `closes_at`** takes no more answers in the screen; the core counts what
  arrives all the same.
- **A viewer** is offered no write: the forms and the edit and delete actions are not
  shown. The core's refusal is the backstop, not the screen.
- **One's own**: edit and delete are offered on one's own posts, comments and messages
  only. An invite is offered to admins only.
- **An album without a cover** shows a placeholder, not a photo of the shell's choosing.
- **QR**: an invite's QR is its link; the device page's QR is the core's `pairingCode()`.
  Since 2027-01-01 that code carries a secret of the device (`02-device.md`): a shell shows
  it and offers it to copy, and never sends or logs it.
- **An approval is of what the screen showed** (2027-01-01): `approveKeyRequest` takes the
  request's id and the `device_id`, `fingerprint` and `invite_verified` of the
  `PendingRequestView` the person looked at, and fails with an `ApprovalError` a shell words:
  `gone`, `changed` (the server offers another device or key under the request than was
  shown: say both fingerprints, approve nothing), `needs_pairing` (nothing is shared with
  that device; scan or paste its code, or send it a link) and `failed`. A request with
  `needs_pairing` offers no tap.
- **The ninth section is called Map** (round 26); its list is headed Recommendations.

## Order

1. **The core's derivations** (`core/`, one branch): the timeline projection, the
   calendar and balance derivations, poll tallies, unread counts, the message retention
   sweep, export, what a pairing QR says and its scan, and whatever of the Connect API
   the facade does not expose yet. Exported through UniFFI and wasm-bindgen, with
   conformance tests and the scenarios F70-F79 written into `03-testing.md`.
2. **Each shell, first pass** (one branch per shell, beside 1): on the phones the
   feature suite F01-F64 the browser already carries; on all three the screens above
   that need only what the core has today (every object's create, list, edit, delete),
   media, the invite's QR, the wake-up dispatcher and the push token source.
3. **Each shell, second pass** (after 1 is in `dev`): the derived views (the timeline's
   activity, birthdays, balances, tallies, unread), the calendar mirror or `.ics`,
   pairing by scan, export.
4. **The map** (`08-map.md`, after 3, and once `basable-maps` serves the planet): its
   spikes, the core's map and location calls, then the map and live positions in each
   shell's Map section. Until then the section is its list of recommendations.

## Where the shells stand (2026-11-06)

Steps 1 to 3 of the order are in `dev` for all three shells: the core's derivations and
its second round (what the shells' first passes found missing), and on each shell every
section of the screen map, the feature suite by number, and what every shell writes the
same. Each was run and looked at, not only tested: the browser in Chrome at a phone's
width, Android as a preview APK on an emulator, iOS with a UI test that drives every form
on the simulator. The previews draw the real screens over the core's in-memory server.

**Left in the order:** step 4, the map and live location (`08-map.md`). The core's half of
live location is built (2026-12-24, below); the map waits for `basable-maps` and for a
browser of another project being admitted to its bucket.

**What the core offers that no shell uses yet** (2026-12-24, for the next round):

- Live location on the phones: `shareLocation(groupId, untilMs)`, `stopSharing(groupId)`,
  `locationFix(lat, lng, accuracyM, atMs)` answering a `LocationFixReport { written, ended }`,
  `sharing()` answering `LocationSharing { groupId, untilMs }`, and `liveLocations(groupId)`
  answering `LiveLocation { userId, geo, accuracyM, recordedAtMs, ageMs, untilMs, mine }`;
  the browser has `liveLocations` only. `SyncReport.sharing_ended` names the groups whose
  share a sync ended. No `GroupSection` for the map yet (`08-map.md`).
- `SyncReport.failures`, one `SyncFailure { group_id?, kind }` per line of `failed`, the
  kind one of `unreachable`, `server_failed { detail }`, `refused { code, detail }`,
  `no_key` and `other { detail }`: a shell words a failure and shows `unreachable` as
  offline. Every shell reads `failures` now (2026-12-24); `failed` stays as the log line,
  with the step that failed, and is shown nowhere.
- `logout` ends every share the device runs: the share is forgotten at once and the
  position's tombstone waits in the outbox for that person's next sync. The phones' own
  stop and sync before signing out stay, so the position goes at once when the network
  allows.
- A sign-in service nobody answers for (the network, or a proxy's 502 to 504) is
  `CoreError::Api` with `unavailable`, as every other part of the server says it, and no
  longer `Login`: `start_login`, `finish_login`, `restore_session` and `known_session`.
- `RefusedWrite.text`: for a refused `note_update` (a body of bytes), the note's text with
  it, as the person had it; none for any other write.
- A reaction taken back and given again, or any singleton made again after its delete,
  reaches the others: the core writes it on the tombstone's seq. Before, the tombstone
  dropped it at the push. Nothing for a shell to change.
- `edit_object` never rewrites an object a newer version of the app wrote (its schema
  version above the core's for its type): `CoreError::NewerObject { id, schema_version,
  supported_version }`, before the outbox (`kind` `newer_object` in the browser). The
  phones' exhaustive matches have a line for it already; the browser shows its message.

**The browser's part of it is built** (2026-12-24): the members screen says who shares
their position, how long ago it was taken and until when (`liveLocations`, read again at
every sync and at the first share's end), in words until the map, never where and with no
way to share; it reads `failures` instead of `failed` and shows `unreachable` as offline;
an unreachable sign-in service is said as that, with a retry; a refused note's writing is
told with its `text`; `newer_object` says to update the app. A photo's `taken_at` is read
from the picked JPEG's EXIF before the resize, at every quality, as Android does.

**The browser's sign-out ends the session** (2027-01-01, from the security review): "Sign
out" went to Kratos's logout flow as a page, which answers JSON and ends nothing, so the
cookie's session lived on for its 24 hours and the next person at that browser was signed
in. The browser now asks the flow for the session's logout token and ends the session with
it, and shows the sign-in screen only when Kratos has said the session is over; when it
cannot, the page says the person is still signed in (`frontend/react/README.md`,
"Sign-out"). The core's `logout` is unchanged: on the web it is what forgets the identity,
and its word to Kratos is for a phone's session token.

**A remembered browser can forget** (2027-01-01, the same review): the device secret and
the store with every group key stayed in the browser's profile whatever the person did, and
unticking "Remember this browser" only opened a second device beside the first. Unticking
it, "Sign out and forget this browser" and deleting the account now erase the secret, the
store and the core's secrets, after the browser took itself out of the person's devices
(`removeDevice` of itself, which the core already had) and sent what it had not sent.
"Sign out" alone still keeps a remembered browser for the next sign-in, and says so.

**What a remembered browser keeps is sealed** (2027-01-01, the same review): the device
secret and the store's rows, the group keys among them, were plain bytes in IndexedDB. They
are AES-256-GCM ciphertext now, under a non-extractable WebCrypto key the browser keeps in
IndexedDB and fetches once at open (`frontend/react/src/core/seams/sealed.ts`). It is the
part of the design's "non-extractable WebCrypto key" the seams allow today: the values at
rest are no longer the keys, but the secret is still in the page's memory while the app is
open. The rest waits, as before, on a `DeviceKey` seam that can wait in the core.

**The browser's page has a Content-Security-Policy** (2027-01-01, the same review): script
and style from the site only, the core as wasm, images from the site, `data:` and `blob:`,
connections to the site and to the two environments' private buckets, nothing else. It is a
`<meta>` element in `index.html`, since the site is files in a bucket; the platform's two
headers stay as they are. `frontend/react/README.md`, "The page's policy", has each line,
what was left out (`form-action`, until a sign-in against the real provider can be walked)
and how it was proven in Chrome. A shell feature that reaches a new host, the map first,
adds it there.

**Left in the core**, reported by the shells; none stops a screen:

- No value says who last edited it, so the timeline names nobody for a ticked todo and
  has no entry for an edit. A field on every type; a call for the user.
- A viewer cannot write their own member profile, because the relay refuses every write
  of a viewer, so a viewer has no name in a group.
- A refused delete's cascade is reported object by object.
- The export has no full-size files. A subgroup's keys after a rotation take one sync on
  each side, since the server lands a generation only for a holder of the one before.
- For tests only: nothing puts another public key under a device's id through the
  bindings, so a pairing mismatch is tested on its wording.

**Left per shell:**

- Web: `taken_at` from a JPEG only; a kept file lives only as long as the tab; the
  non-extractable device key (its secret is sealed at rest since 2027-01-01, above), OPFS
  and a worker still wait on the core's seams. Its positions
  scenario stands in for the phone, since the browser's core has no sharing call a test
  could use.
- Android: Compose is not rendered in tests (the model is tested, the preview APK is
  looked at); push has never met a real Firebase project. Live location is built without
  the map (2026-12-24, F99 passes): sharing for 15 minutes, an hour or 8 hours from a
  group's Members page, the platform's `LocationManager` in a foreground service of type
  location with its notification and Stop, the notice on every screen, and the others'
  positions as words on Members (who, how long ago, until when, never where); the pins
  wait for the map. It reads `failures`, no longer `failed`; words an unreachable sign-in
  service as such, with a retry, and stays signed in while it cannot check a session; and
  shows a refused note's text and `NewerObject` in plain words. A share the system ends
  with the app behind the screen takes no fixes until the app is in view again.
- iOS: (2026-12-24) uses all of the core's new interface above: live location shared from a
  group's menu for 15 minutes, an hour or 8 hours, with the notice and a Stop under every
  screen, `CLLocationManager` in the background only while a share runs, and the others'
  positions as text on the members screen until the map (F99); `failures` read by kind,
  `unreachable` shown as offline; the sign-in service away said as such, with a retry; a
  refused note's text; `NewerObject` in words. Left: no full-size photo is kept, so the phone
  can put back a ticket the bucket lost but not a photo; push needs the entitlement a
  provisioning profile brings; the background positioning was seen on the simulator only.
- All three: a look on real phones. The camera, a scan between two devices, a real push,
  the share targets and how reactions look were seen on no hardware.

**Calls made on the way that are the user's to overrule:**

- A group deleted on the server is reported and kept until its person forgets it, where
  `02-group.md` says a device purges it: devices are the store, and a server that lost
  its database or lied would otherwise empty them.
- A viewer's refused writes are final: promoting them later does not bring the writes
  back; the notice keeps their words.
- A phone keeps the files it may have to put back (tickets) decrypted in its own private
  directory, and a refused write's words in its preferences until seen.
- `original` upload quality keeps what the camera wrote into the file.
- Any device that holds the keys rotates them when a member is gone, a viewer's too.

## Waits on a person

Not code, and nothing above is blocked on it: the Apple Developer account, signing and
TestFlight; the Play Console and its upload key; a Firebase project (its values turn the
Android push source on) and an APNs key (the server's push secret); Sign in with Apple
before an App Store submission; an icon.

The map itself is a decision, not a missing screen: every embedded map fetches tiles,
and whoever serves them sees the area a device looks at, Apple's MapKit and Google's SDK
included. No shell embeds a third party's map. The list ships first; the map comes with
tiles the project serves itself, designed in `08-map.md` and built as step 4 above.
