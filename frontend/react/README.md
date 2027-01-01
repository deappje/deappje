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
| `//frontend/react:test` | vitest (it builds `dist/` too, for `policy.test.ts`): the seams' unit tests, the end-to-end test of two browsers over the core's in-memory `ModelServer`, the unit tests of what is the browser's own (the resize, the EXIF reader, the QR, the calendar file, amounts, the timeline's, the shared positions' and the sync failures' wording, ending the cookie's session), and the feature suite (`src/*.feature.test.ts(x)`: F01-F34, F37, F39-F44, F52 and F60-F88 of `docs/01-deappje/03-testing.md` by their own number, with F19, F36, F38, F54, F55 and F89 inside the scenarios that show them, the members screen's shared positions (`08-map.md`, L8) and the browser's own, "Remember this browser" and forgetting it (`remember.feature.test.tsx`); the screens under jsdom, through the app's own routes) |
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
                   and guards it: closed at once, freed when no call is in flight;
                   forgets a remembered browser (`forgetBrowser`)
    objects.ts     every object type's fields in the core's names, typed
    session.ts     how the cookie session reaches the core and how it is ended;
                   "remember this browser"
    seams/         random, clock, secrets, deviceKey, storage, transport;
                   sealed.ts seals what a remembered browser keeps
    testing.ts     the tests' world: browsers over the wasm ModelServer
    e2e.test.ts    two browsers over the wasm ModelServer
  media/
    image.ts       a picked image at the upload quality, its thumbnail within
                   64 KiB, when it was taken; the canvas raster
    exif.ts        when a picture was taken, from the EXIF of the JPEG as picked
    quality.ts     the upload quality: this browser's, and a group's own on top
    attach.ts      a photo or a file attached through the core (`attachFile`),
                   its name and type on the reference
    kept.ts        the bytes of what this tab attached and fetched, to put a file
                   back when the bucket let it go
    show.ts        bytes the core handed over, as something the browser shows
    platform.ts    the two things a test stands in for: the raster, the download
    Qr.tsx         a QR code drawn as SVG
    testing.ts     the tests' model of the canvas, and a QR scanner
  *.feature.test.ts(x)  the feature suite, one file per block of 03-testing.md
  App.tsx          opens the client on who the device knows is signed in, signs
                   out, the routes (Screens), syncs
  router.ts        in-app navigation (no reload: a session-only key would be lost)
  sync.ts          sync on load, on focus and every 30 s while visible
  report.ts        what a sync's report asks of a shell: what is told, in words,
                   what did not go (`failures`) in words, and a file a holder
                   is asked for
  screens/         SignIn, Groups, Approvals, ThisBrowser, Join, Notices, Unread
    use.ts         useRead, useWrite, useDerived: what every screen reads, writes
                   and has the core derive through
    testing.tsx    what the screen scenarios share
    group/         Group (the sections, the three pages, the group read for the
                   page that is shown: data.ts), Timeline (+ activity.ts), Chat,
                   Photos, Lists, Notes, Calendar (+ ics.ts), Polls, Money
                   (+ Tickets, amounts.ts), Places, Members (+ positions.ts),
                   Invite, Settings;
                   parts.tsx is what several of them draw the same way
  Auth.tsx         Kratos's browser-flow pages (/auth/login, ...)
```

### Routes

The path is the state, so a reload, the back button and a shared link land
in the same place (the bucket answers every path with `index.html`).

| Path | Screen |
|---|---|
| `/` | Groups, subgroups under their parent, what is unread beside each |
| `/g/<group>` | the group, on its timeline (a side chat: on its chat) |
| `/g/<group>/chat`, `/photos`, `/lists`, `/notes`, `/calendar`, `/polls`, `/money`, `/places` | its sections, in the order of `docs/01-deappje/07-shells.md`; the ninth is called Map and is at `/places` |
| `/g/<group>/photos/<album>`, `/photos/<album>/<photo>`, `/lists/<list>`, `/notes/<note>`, `/calendar/<YYYY-MM>`, `/money/<pool>` | an album, a photo, a list, a note in its editor, a month, a pool |
| `/g/<group>/members`, `/invite`, `/settings` | what a group has beside its sections |
| `/approvals`, `/browser`, `/join/<code>#<secret>` | key requests and pairing, this device, an invite link opened here |

### The rule the screens keep

A screen renders what the core answers and does what only the browser can
(`07-shells.md`). It reads the group for the page that is shown
(`screens/group/data.ts`: `listObjectsOf` with the types that page draws,
`knownGroups`, `knownMembers`) and looks things up in that: an object's
children, an object by id, a member's name. It sorts and formats. It does
not derive: the timeline's activity, the calendar with its birthdays, the
shares and balances, a poll's tally, the unread counts, the export and
what a pairing QR says are one call of the core each (`useDerived`), asked
again whenever the group was read again, and drawn as answered.

What every shell writes the same is written as `07-shells.md` has it:
the upload qualities, the thumbnail, a day as its midnight UTC and an
all-day event to the midnight after its last day, the general pool by the
core, a reply under its thread's first message, a ticket's transfer, no
answer taken on a closed poll, no write offered to a viewer.

A client is closed while screens may still be mounted ("Remember this
browser" reopens the core). `client.ts` therefore refuses a call on a
closed client with `ClientClosed` before it reaches the wasm, and frees the
wasm object only when no call is in flight: wasm-bindgen's `free()` takes
the object from under a pending call, and a call on a freed object throws
"null pointer passed to rust" out of a microtask and never settles. The
hooks in `use.ts` drop such a refusal, and an answer that a later read
overtook.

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
| DeviceKey | the core's own `SoftwareDeviceKey` over 32 secret bytes: in memory for the session, in IndexedDB when remembered, sealed there | the same, from a chosen secret |
| Storage | IndexedDB, every row sealed, opened whole into memory before the core opens, sealed and written through behind every `put`/`delete` | memory; IndexedDB through `fake-indexeddb` |
| Transport | `fetch` with the cookie for the origin, none for a presigned bucket URL | the wasm `ModelServer`, which is a Transport |

**Sign-in** is Kratos's browser flow: "Sign in with Basable" goes to
`/.ory/self-service/login/browser` and comes back with a cookie. The core
keeps a session *token* and sends it as `x-session-token`; the cookie is
not readable from JavaScript, so the app hands the core the marker
`cookie` (`session.ts`), the core asks whoami and registers the device as
if signed in by token, and the transport drops that one header so Kratos
and the API read the cookie. "Remember this browser" is chosen on the
sign-in screen, before the device exists.

**Sign-out** ends that cookie's session, which only Kratos can: the page
cannot read or clear the cookie, and the core's `logout` speaks for a
session token, which the browser has none of (Kratos answers the marker
with 403). So `session.ts` does Kratos's two steps for a browser, both
with `fetch` on the app's own origin: `/.ory/self-service/logout/browser`
answers the session's `logout_token` (401 when the browser holds no
session, which is signed out already), and `/.ory/self-service/logout`
with that token ends the session and clears the cookie (204). Only then
does the core forget who was signed in, the sign-in screen show and the
page load again from `/`, so nothing of the session stays in the tab's
memory. When Kratos cannot be asked or refuses, nothing is undone and the
page says so: "Signing out did not work: ... You are still signed in
here". A browser that is not remembered takes itself out of the person's
devices between the two steps, while the session still lives. Until
2027-01-01 the app went to the first address as a page, which shows the
flow's JSON and signs nobody out: the session lived on for its 24 hours.
Checked against Kratos v26.2.0, the version deployed, run locally: the
flow and the logout answer as written here, and `whoami` is 401 after.

**Remember this browser** keeps three things in the browser's profile:
the device secret (IndexedDB `deappje-device`), the core's store with
every group key and every row (IndexedDB `deappje`), and in `localStorage`
the core's secrets (the device id, who last signed in, the cookie marker),
the choice itself and the preferences, all under `deappje.`.

The secret and every row of the store are **sealed** before they reach
IndexedDB (`seams/sealed.ts`, 2027-01-01; they were plain bytes before):
AES-256-GCM under a key the browser makes on first use with
`extractable: false` and keeps in `deappje-device` as a CryptoKey, a
nonce per value, the value's name authenticated with it so a row put
under another name does not open. The key is fetched once at open and
everything is opened into memory before the core starts, as before; a
write is sealed behind the seam's answer, in order. What an earlier
version kept as plain bytes is read and sealed where it lies. A browser
that can no longer read its key (a profile restored where its keys do not
follow) opens nothing: it drops the rows, makes a new secret and drops
the device id the core kept, so it starts as a new device. The rows'
names (`k/<group>/<n>`, ids of groups and objects) and `localStorage`
are not sealed; no key is in them. Where the page has no WebCrypto (not
https) nothing is kept at all: the browser is one for the session.

This is what the seams allow without the core changing, and it is less
than the design asks for. It keeps the secret and the group keys out of
anything that reads the databases' values: a developer tool, a storage
export, a script that copies IndexedDB elsewhere gets ciphertext and a
key it cannot read out. It does not keep them from a script that runs in
the app's origin while a person uses it, which can ask the browser to
open them as the app does and can use the core itself; nor, in a browser
that writes its CryptoKeys into the profile unprotected, from whoever
reads the profile's files and knows their format. So a remembered browser
is still for a computer that is one's own, and there are three ways to
make it forget
(`forgetBrowser` in `client.ts`, called by `App.tsx`), each erasing all
three:

- **Unticking "Remember this browser"**, on "This browser" or on the
  sign-in screen. Signed in, the browser first syncs what it had not
  sent, then takes itself out of the person's devices (`removeDevice` of
  itself), erases, and goes on as a new device for the tab. It says what
  it did, and when the server could not be reached, that it is still
  listed and where to take it out. Signed out it can only erase, and says
  the device may still be listed.
- **"Sign out and forget this browser"**, which a remembered browser
  offers beside "Sign out": the same, and the session ended.
- **Deleting the account.**

"Sign out" alone keeps a remembered browser as it is, for the next
sign-in, and the page says so. Erasing waits for the client to be freed
(`Client.freed()` resolves when the database is closed behind the last
write), empties each object store before deleting its database, so
another tab that keeps its connection open delays only the deletion, and
a connection of this app closes when another tab asks it to. Until
2027-01-01 nothing was ever erased: unticking only opened a second
device beside the first and left the secret and the keys where they were.
Ticking it while signed in takes the tab's device out of the person's
devices as well, since the remembered one replaces it.

## The page's policy

`index.html` carries a Content-Security-Policy as a `<meta>` element, the
first thing in the page after the charset (2027-01-01). The site is static
files from the environment's bucket, so the page is the only place this
repository can say it; the platform adds two headers of its own to every
answer, `Content-Security-Policy: frame-ancestors 'self' https://basable.com`
(its editor frames the site) and `X-Content-Type-Options: nosniff`. A
browser holds the page to both policies.

```
default-src 'none';
script-src 'self' 'wasm-unsafe-eval';
style-src 'self';
img-src 'self' data: blob:;
connect-src 'self' https://abandon-above-toss.private.s3.basable.dev
                   https://abandon-above-toss.private.s3.basable.live;
base-uri 'none'
```

| Directive | What the app needs it for |
|---|---|
| `default-src 'none'` | Everything not named below is refused: frames, plugins, fonts, media, workers, a manifest. The app has none of them. |
| `script-src 'self' 'wasm-unsafe-eval'` | The bundle under `/assets/`, and the core, which is WebAssembly: without `'wasm-unsafe-eval'` the browser refuses to compile it. No inline script, no `eval`. |
| `style-src 'self'` | The one stylesheet under `/assets/`. No inline style: React sets a `style` prop through the element's style object, which the policy does not govern. |
| `img-src 'self' data: blob:` | A thumbnail or an avatar travels inside its object and is shown from a `data:` URL; a full-size photo or a ticket's file is decrypted by the core and shown from a `blob:` URL (`media/show.ts`). A ticket opened in a new tab is a `blob:` document, which inherits this policy: a picture needs `blob:` here, and Chrome's PDF viewer draws a PDF under it. |
| `connect-src` | `'self'` is the API, Kratos and the `.wasm`. The two hosts are the environments' private buckets, where the core's presigned uploads and downloads go: `storage` presigns a URL and puts it on `S3_PRIVATE_URL`, which the platform names `<words>.private.s3.basable.dev` on preview and `<words>.private.s3.basable.live` on live. The same `index.html` serves both, so both are named, whole: no wildcard that another tenant's bucket would match. |
| `base-uri 'none'` | No `<base>` moves the page's relative addresses. |

What is not in it, on purpose:

- **`form-action`.** The sign-in page (`Auth.tsx`) posts Kratos's form to
  `/.ory/`, and Kratos answers with a redirect to the provider, on
  basable.com. Chrome holds a form's redirects to `form-action` (tried:
  with `'self'` alone it refuses the redirect and the sign-in stops).
  Naming the provider's hosts needs a sign-in walked in a browser against
  the real provider, which could not be done when this was written; until
  it is, the directive stays out instead of guessed.
- **`frame-ancestors`, `sandbox`, `report-uri`**: a `<meta>` policy cannot
  carry them. Framing is the platform's header.

When the app is to reach another host, it joins the policy first: the map
(`08-map.md`) will read tiles from `basable-maps`' bucket and run
MapLibre's workers, which is a host in `connect-src` and a `worker-src`.
When the platform renames an environment's bucket, or the project's words
change (`environments.bzl`), the two hosts follow. A wrong host does not
show as a policy error to the person: an upload or a download fails and
the sync says it could not reach the server, with "violates the following
Content Security Policy directive" in the console.

The dev server cannot run under it: Vite's React preamble is an inline
script, its styles are `<style>` elements and its reload is a WebSocket.
`vite.config.mjs` admits those three for `serve` only; the build leaves
the page as written.

How it is held: `src/policy.test.ts` pins the policy and checks the page
as it ships (`dist/index.html`, which the test target builds): the policy
before anything it governs, nothing inline, every address a path on this
origin, no `eval` in the bundle. How it was proven (2027-01-01): the built
`dist/` served as the platform serves it, its two headers included, over
the core's in-memory server behind real HTTP, and walked in Chrome with
the console open: sign-in through the Kratos form and a provider on
another origin, groups and a subgroup, a post with a photo (uploaded to
the bucket, its thumbnail from `data:`, full size from `blob:`), chat, an
album and a photo with a comment and a reaction, a list, a note, an
event and its `.ics` download, a poll, an expense with a PDF ticket
opened in a new tab, a place with its link, members, an invite with its
QR, an approval, the group's picture and export, a join link, "This
browser", both ways of signing out and unticking Remember. No policy
violation was reported. Then, from that page, what the policy is for: a
request to another tenant's private bucket, to this project's public
bucket and to any other host, a beacon, a WebSocket, an image and a
script from elsewhere, an inline script, handler and style, `eval`,
`new Function`, a frame and a `<base>` were each refused, and a request
to each of the two private buckets was let through. Chrome only: Safari
and Firefox were not walked. `'wasm-unsafe-eval'` is understood from
Chrome 97, Firefox 102 and Safari 16; an older browser refuses the core
under this policy and the page says the core did not load.

## What it does and does not do yet

Does:

- **Session and device**: sign in; register this browser as a `web`
  device; open without a network on what the browser holds, as who last
  signed in, saying it is not fresh (`knownSession`, `knownGroups`,
  `knownMembers`); a sign-in service nobody answers for (`api`
  `unavailable`) when the browser never heard who is signed in is said as
  that, with "Try again", never as a failed login; sync on load, on focus
  and every 30 seconds, and act on what the sync reports. What a sync
  could not do is read from `failures`: a part of the server that could
  not be reached (`unreachable`) is the offline state, like no network at
  all, and every other kind is worded on the indicator's "sync failed".
  An edit of something a newer version of deappje wrote (`newer_object`)
  says to update the app. Approve pending key requests (fingerprint,
  platform, whether the invite vouches) or a device by its pasted pairing
  code; join by a pasted or opened invite link. "This browser" shows the
  fingerprint, the core's pairing code as a QR and as text to copy, the
  upload quality, "Export everything", signing out (Kratos ends the
  cookie's session, or the page says it could not; a browser that is not
  remembered takes itself out of the person's devices, a remembered one
  stays or is told to forget) and deleting the account, which ends the
  session and erases what the browser kept.
- **Groups**: list and create, a subgroup under its parent, a group
  without keys in its waiting state, what is unread beside each. A group
  that is gone (deleted, left elsewhere, removed from) is told once and
  kept, read only, until the person forgets it; it can be exported.
- **A group's sections**, each at its own path, with what is unread beside
  it; a section that is shown is seen:
  the timeline (the core's projection: posts with photos, comments and
  reactions between the folded activity, each line leading to what it is
  about; narrowed by kind, a page at a time, a subgroup's among it);
  chat (oldest first, a reply under the start of what it answers, photos,
  side chats; deleting a thread's first message asks first);
  photos (albums with covers, an album, a photo at full size with caption,
  comments and reactions, setting the cover);
  lists (items in `pos` order, tick, assignee, due, reorder, rewording);
  notes (by title; the editor over the core's sessions, so what is typed
  while a sync brings someone's change is merged);
  the calendar (a month as the core derives it: events, each occurrence of
  a yearly one, the members' birthdays; one form that refuses an end
  before its start; "Export .ics" of the month or of a year from it);
  polls (a choice or dates; one's own vote; the core's tally with who said
  what and the options in the lead; the author rewords the options);
  money (pools with the general pool first; expenses split equally, by
  weight or in exact amounts with the core's shares, in the form before
  anything is written too; balances per currency and "settle up"; a
  settled pool archived; settlements; ticket shares with their file);
  Map (the recommendations by category with comments and reactions, a
  position typed as coordinates; a list, no map yet).
- **Members, invite, settings**: the members with roles, who shares their
  position now with how long ago it was taken and until when (the core's
  `liveLocations`, read again at every sync and when the first share
  ends; never where, and no way to share: phones share, the browser
  shows), an admin's role change and removal followed by a key rotation, the group's devices and
  taking out one's own, a subgroup's members from the group above, one's
  own profile, leaving; an invite (an admin's) with its role, expiry and
  uses, the link, a QR of the link, copy and the share sheet; the group's
  profile, this browser's upload quality for the group, "Export this
  group", and for an admin deleting the group for everyone.
- **A viewer** is offered no write anywhere: no form, no edit, no delete.
- **Media**: wherever a photo is attached, a file input. At standard (1600
  px on the longest edge, the default) and high (2560) the image is drawn
  on a canvas and encoded again as JPEG, which drops what the camera wrote
  into the file; at original the file goes as picked. The thumbnail is 320
  px on the longest edge and gives up quality, then size, to stay within
  64 KiB. When it was taken (`taken_at`) is read from the EXIF of the file
  as picked, before it is resized, at every quality: DateTimeOriginal at
  OffsetTimeOriginal when the file has it, in the browser's time zone when
  not, as Android reads it; a file that does not say leaves it unset, and
  a photo at full size says when it was taken. Files are attached through the core without a network and
  uploaded by the next sync; their reference carries their name and type.
  A file the bucket let go is asked for from the group's devices, and this
  browser puts back what it still holds the bytes of.
- **What a sync has to tell** stands above the page until dismissed:
  messages a group no longer keeps, a write the server refused (with the
  words that did not go; for a note, its text as the person had it), a
  dropped or unmergeable edit, a device's changed key.

Does not yet:

- A photo's `taken_at` from anything but a JPEG (a PNG's or a WebP's
  EXIF, a HEIC the browser hands over as it is): it is left unset.
- The files this tab attached or fetched are held in memory only: a
  browser opened again supplies none of them, and the tickets one holds
  are not kept for a gate without a network. A full-size image needs the
  server unless it was fetched in this tab.
- A side chat is not marked as one in the groups list (it is listed under
  its parent like any subgroup).
- A mismatch at pairing is told in words but not driven end to end in the
  suite: the model server offers the browser no way to swap a device's key.
- A second tab of a remembered browser is not told when the first one
  forgets: its database is closed under it, so it goes on in memory, as a
  device the server no longer knows, until it is closed or loaded again.
- `navigator.storage.persist()`, and a Web Worker for the core (which is
  what would make OPFS's synchronous access handles usable and the
  storage seam truly synchronous).
- No map in the Map section yet, by decision: no shell embeds a third
  party's map (`07-shells.md`). The list ships; the map comes with tiles
  the project serves itself (`08-map.md`), and the members' positions
  become its pins then. Until that, they are words on the members screen.
- The positions scenario stands in for the phones: the browser's core has
  no sharing calls and the suite's world holds no phone, so a test core
  answers `liveLocations` as a sharing phone would make it. The core's
  own rules for them are its F98.

Two things the design asks for wait on the core's seams: a
**non-extractable WebCrypto X25519 key** needs `DeviceKey::dh_bytes` to be
asynchronous (`crypto.subtle.deriveBits` returns a Promise), and
**OPFS** on the main thread is as asynchronous as IndexedDB. Until then the
key is held in software, sealed at rest under a WebCrypto key that is
non-extractable, and the store is write-behind, as described above; the
"This browser" page says so. With a `DeviceKey` that can wait, the device's
private half would never be in the page's memory or in the wasm's; the
group keys still would be while the app is open, since the core reads them
from the `Storage` seam as bytes, and keeping those from a script in the
origin would take the core in a worker of its own.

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
