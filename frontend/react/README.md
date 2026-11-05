# The web client

The browser is a full device of the user (`docs/01-deappje/01-architecture.md`,
"The shells"): the shared Rust core (`core/`) compiled to wasm with
wasm-bindgen, and a Vite + React app that renders it. The app holds no
logic the core does not: it never parses an object value, never holds a
group key and never calls the server itself. It provides the six seams the
core needs from the platform (entropy, the clock, secrets, the device key,
the local store, HTTP) and draws screens from what the core answers.

Built by Bazel with rules_js into `dist/`, which the workflow uploads as
the `static` artifact: the platform serves it at `/` from the environment's
public bucket, answering a path that names no file with `index.html` (so
the app's own routes and a pasted invite link load), and the HTTPRoute
sends `/api/` to the app and `/.ory/` to Kratos. No image, no pod.

| Target | What it does |
|---|---|
| `//frontend/react:build` | the production bundle (`dist/`, the `.wasm` content-hashed under `dist/assets/`), the `static` artifact's content |
| `//frontend/react:wasm` | the core's glue and `.wasm` from `//core:core_wasm`, as `src/wasm/` (generated, never committed) |
| `//frontend/react:typecheck` | `tsc` over `src/`, tests included: Vite strips types without checking them, so this test is what fails on a type error |
| `//frontend/react:test` | vitest: the seams' unit tests, the end-to-end test of two browsers over the core's in-memory `ModelServer`, the media and QR unit tests, and the feature suite (`src/*.feature.test.ts(x)`, F01-F69 and F80-F88 of `docs/01-deappje/03-testing.md`; the screens under jsdom, through the app's own routes) |
| `//frontend/react:start` | the dev server (`ibazel run //frontend/react:start`), `/api` proxied to an app on localhost:8080 and `/.ory` to a Kratos on localhost:4433 |

```sh
bazel test //frontend/react/...        # typecheck + tests (builds the wasm)
bazel build //frontend/react:build     # dist/
ibazel run //frontend/react:start      # the dev server, rebuilding the wasm on a core change
```

## How it is put together

```
src/
  wasm/            generated: deappje_core.js (+ .d.ts), deappje_core_bg.wasm
  core/
    load.ts        instantiates the wasm once
    client.ts      opens a Core over the seams, remembered or for the session,
                   and guards it: closed at once, freed when no call is in flight
    objects.ts     every object type's fields in the core's names, typed
    session.ts     how the cookie session reaches the core; "remember this browser"
    seams/         random, clock, secrets, deviceKey, storage, transport
    testing.ts     the tests' world: browsers over the wasm ModelServer
    e2e.test.ts    two browsers over the wasm ModelServer
  media/
    image.ts       a picked image resized to the upload quality, its thumbnail
                   within 64 KiB; the canvas raster
    quality.ts     the upload quality: this browser's, and a group's own on top
    attach.ts      a photo or a file handed to the core (uploadFile, the reference
                   written into the object)
    show.ts        bytes the core handed over, as something an <img> shows
    Qr.tsx         a QR code drawn as SVG
    testing.ts     the tests' model of the canvas, and a QR scanner
  *.feature.test.ts(x)  the feature suite, one file per block of 03-testing.md
  App.tsx          opens the client, signs out, the routes (Screens), syncs
  router.ts        in-app navigation (no reload: a session-only key would be lost)
  sync.ts          sync on load, on focus and every 30 s while visible; what must
                   be written before a sync pulls
  screens/         SignIn, Groups, Approvals, ThisBrowser, Join
    use.ts         useRead and useWrite: what every screen reads and writes through
    testing.tsx    what the screen scenarios share
    group/         Group (the sections, the three pages, the group read once for
                   all of them: data.ts), Timeline, Chat, Photos, Lists, Notes,
                   Calendar, Polls, Money (+ Tickets), Places, Members, Invite,
                   Settings; parts.tsx is what several of them draw the same way
  Auth.tsx         Kratos's browser-flow pages (/auth/login, ...)
```

### Routes

The path is the state, so a reload, the back button and a shared link land
in the same place (the bucket answers every path with `index.html`).

| Path | Screen |
|---|---|
| `/` | Groups, subgroups under their parent |
| `/g/<group>` | the group, on its timeline |
| `/g/<group>/chat`, `/photos`, `/lists`, `/notes`, `/calendar`, `/polls`, `/money`, `/places` | its sections, in the order of `docs/01-deappje/07-shells.md` |
| `/g/<group>/photos/<album>`, `/photos/<album>/<photo>`, `/lists/<list>`, `/notes/<note>`, `/money/<pool>` | an album, a photo, a list, a note in its editor, a pool |
| `/g/<group>/members`, `/invite`, `/settings` | what a group has beside its sections |
| `/approvals`, `/browser`, `/join/<code>#<secret>` | key requests, this device, an invite link opened here |

### The rule the screens keep

A screen renders what the core answers and does what only the browser can
(`07-shells.md`). It reads the group once (`screens/group/data.ts`:
`listObjects`, `listGroups`, `listMembers`) and looks things up in that:
an object's children, an object by id, a member's name. It sorts and
formats. It does not derive: balances, tallies, the calendar's birthdays
and occurrences, the timeline's activity, unread counts, export and what a
pairing QR says are the core's, and a screen that needs one shows what was
written and leaves the rest out until the core has it.

A client is closed while screens may still be mounted ("Remember this
browser" reopens the core). `client.ts` therefore refuses a call on a
closed client with `ClientClosed` before it reaches the wasm, and frees the
wasm object only when no call is in flight: wasm-bindgen's `free()` takes
the object from under a pending call, and a call on a freed object throws
"null pointer passed to rust" out of a microtask and never settles.
`useRead` and `useWrite` drop such a refusal, and an answer that a later
read overtook.

The wasm exports (`core/src/wasm.rs`) are the `Core` class with every
method of the facade as a Promise, `SoftwareDeviceKey` and `ModelServer`.
Records cross as plain objects with the core's field names (`group_id`,
`authored_at_ms`), ids as text, byte fields as number arrays, and a failure
rejects with an `Error` whose `kind` names the core's error variant
(`CoreError` in `src/wasm/deappje_core.d.ts`).

### The seams

| Seam | In the browser | In a test |
|---|---|---|
| Random | `crypto.getRandomValues` | the same (Node has it) |
| Clock | `Date.now()` | a fixed clock |
| Secrets | `localStorage` when remembered, memory otherwise | memory |
| DeviceKey | the core's own `SoftwareDeviceKey` over 32 secret bytes: in memory for the session, in IndexedDB when remembered | the same, from a chosen secret |
| Storage | IndexedDB, read whole into memory before the core opens, written through behind every `put`/`delete` | memory; IndexedDB through `fake-indexeddb` |
| Transport | `fetch` with the cookie for the origin, none for a presigned bucket URL | the wasm `ModelServer`, which is a Transport |

**Sign-in** is Kratos's browser flow: "Sign in with Basable" goes to
`/.ory/self-service/login/browser` and comes back with a cookie. The core
keeps a session *token* and sends it as `x-session-token`; the cookie is
not readable from JavaScript, so the app hands the core the marker
`cookie` (`session.ts`), the core asks whoami and registers the device as
if signed in by token, and the transport drops that one header so Kratos
and the API read the cookie. "Remember this browser" is chosen on the
sign-in screen, before the device exists.

## What it does and does not do yet

Does:

- **Session and device**: sign in, register this browser as a `web`
  device, sync on load, on focus and every 30 seconds, approve pending key
  requests (fingerprint, platform, whether the invite vouches), join by a
  pasted or opened invite link. "This browser" shows the fingerprint large,
  the core's pairing code as a QR and as text to copy, the upload quality
  for every group without one of its own, and signs out (the core's
  session, then Kratos's cookie).
- **Groups**: list and create, a subgroup under its parent (made from the
  parent's settings), a group without keys in its waiting state.
- **A group's sections**, each at its own path: the timeline (posts with
  photos, comments and reactions; edit and delete on one's own), chat
  (oldest first, a reply under the start of what it answers, photos),
  photos (albums with covers, an album, a photo at full size with caption,
  comments and reactions, setting the cover), lists (items in `pos` order,
  tick, assignee, due, reorder), notes (by title; the editor, which ends
  its session before every sync so two devices' edits merge in the core),
  the calendar (events by date, one form that refuses an end before its
  start), polls (a choice or dates; one's own vote, changed in place),
  money (pools with the general pool first, expenses split equally, by
  weight or in exact amounts, settlements, ticket shares with their file),
  places (venues by category with comments and reactions; a list, no map).
- **Members, invite, settings**: the members with roles, an admin's role
  change and removal followed by a key rotation, one's own profile (name,
  picture, birthday), leaving; an invite with its role, expiry and uses,
  the link, a QR of the link, copy and the share sheet; the group's
  profile (name, description, picture, message retention, a subgroup's
  kind) and this browser's upload quality for the group.
- **Media**: wherever a photo is attached, a file input; the image is
  decoded, drawn on a canvas at the upload quality (small 1280, medium
  2048, large 4096 px on the longest edge, never enlarged) and re-encoded
  as JPEG, which also drops what the camera wrote beside the pixels; the
  thumbnail is 320 px on the longest edge and gives up quality, then size,
  to stay within 64 KiB. The core encrypts and uploads (`uploadFile`) and
  fetches and decrypts (`downloadFile`). A ticket's file goes up as picked.

Does not yet, because it is the core's to derive (the second pass of
`07-shells.md`): balances and "settle up", archiving a settled pool, poll
tallies, the members' birthdays and a yearly event's occurrences in the
calendar, the timeline's collapsed activity, unread counts, the message
retention sweep, export (a group, everything), `.ics`, and pairing by
scanning a device's QR (the QR on "This browser" says the fingerprint it
shows; what a pairing code says is the core's).

Does not yet, for other reasons:

- A side chat (a subgroup of kind `chat`) in its parent's chat list: each
  subgroup is a group of its own in the list.
- A viewer still sees the forms; the core refuses what they send, and the
  refusal is what shows. Only the note editor is read-only for a viewer.
- A photo's `taken_at` (the picked file's metadata is not read), a
  venue's position (no map to pick it on; one that is set is kept), editing
  an option of a poll or the text of a todo item.
- Pinning the tickets one holds so the gate needs no network, and
  re-uploading a file the bucket has expired: both need more than the
  facade has (a download that fails says so).
- A full-size image when offline: only the thumbnail travels with the
  object.
- Text typed into a note while a sync brings someone else's change cannot
  be merged by the shell (`saveNote` ends a session against the note as
  the device holds it then): the editor keeps it, does not save it over
  theirs, and asks. A session that spans a sync is the core's to offer.
- Removing a session-only device from the server when it signs out: the
  core has `removeDevice` for it now, and the sign-out does not call it
  yet.
- `navigator.storage.persist()`, and a Web Worker for the core (which is
  what would make OPFS's synchronous access handles usable and the
  storage seam truly synchronous).
- No map in Places, by decision: no shell embeds a third party's map
  (`07-shells.md`). The list ships; the map comes with tiles the project
  serves itself.

Two things the design asks for wait on the core's seams: a
**non-extractable WebCrypto X25519 key** needs `DeviceKey::dh_bytes` to be
asynchronous (`crypto.subtle.deriveBits` returns a Promise), and
**OPFS** on the main thread is as asynchronous as IndexedDB. Until then the
key is held in software and the store is write-behind, as described above;
the "This browser" page says so.

## Dependencies

`package.json` pins exact versions and `pnpm-lock.yaml` is the resolved
graph rules_js builds from. To add a package, add it to `package.json`: the
verify build (`.basable/verify.sh`) resolves it into the lockfile and commits
the refreshed lock. By hand: `bazel run -- @pnpm --dir "$PWD/frontend/react"
install --lockfile-only`. Nothing in `BUILD.bazel` changes, since the build
depends on `:node_modules` as a whole. A package with an install script
needs an explicit answer (`allowBuilds`) in a `pnpm-workspace.yaml` next to
the lockfile; rules_js names the package when it is missing.

The app itself depends on React and on one more package: `qr` (Paul
Miller, MIT or Apache-2.0, no dependencies of its own). Its encoder gives
a QR code's modules, which `media/Qr.tsx` draws; its decoder is used only
by the tests, to read back what the page drew.
