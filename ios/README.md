# ios

The iOS app: Swift and SwiftUI over the client core
(`docs/01-deappje/01-architecture.md`, "The shells"; `05-deployment.md`,
"The apps"). The core (`core/`, Rust) owns the store, sync, the keys and
every object's shape; this shell renders its state and does what only the
platform can: the sign-in in the system browser, the Keychain, the device
key, the files, URLSession, push, the photo picker and the camera.

## What the app does

The screens of `docs/01-deappje/07-shells.md`, "Screen map", by the same
names and in the same order as the other shells. Every screen draws a
model in `application/models/`, and every model asks the core: nothing here
parses an object's value, holds a group key or calls the server.

| Screen | What is there |
|---|---|
| Sign in | The one button; the sign-in in the system browser. |
| Groups | The groups, subgroups under their parent, each with its unread count; a new group; a join by a pasted link, or by one the system opens the app with (`deappje://join/...`); a group this device has no key of yet in its waiting state. Above them what the last syncs did that no screen shows by itself (below), and under them the groups that are no longer the person's, to export or forget. |
| Group | The title, under it the scrolling bar of the nine sections, each with its unread count; a section is marked seen when it is shown. The group's menu leads to Members, Invite, Group settings, "Share my location" (below), "Mark everything as seen" and a new subgroup. A group that is gone says so and points to the groups list. |
| Timeline | The core's `timeline`: posts with their photos, the reactions counted and the comments, and between them the group's other activity, a line each ("Anna added 3 photos to Summer"), which leads to what it names; a subgroup's entries under the subgroup's name; "Show: Everything / Posts only"; a page at a time. A composer for text and photos; edit and delete on one's own. |
| Chat | Messages oldest first; a reply hangs under the first message of its thread and quotes it; photos; edit and delete on one's own, a delete after a confirmation since the replies go with it. The side chats the person is in, and a new one with members picked from the group. |
| Photos | Albums as tiles with the cover each names; an album's photos; a photo full size (fetched and decrypted by the core) with caption, comments, reactions; "Use as album cover". |
| Lists | Todo lists; items in `pos` order with a tick, who it is for, the day it is due; a drag (or "Move up" / "Move down" with VoiceOver) is one edit of `pos`. |
| Notes | Notes by title; the editor over a note session of the core (`openNote`, `saveNoteSession`): saved a moment after the typing stops and on leaving, and merged with what other phones wrote whenever a sync brought it, also while the person types. |
| Calendar | A month of the core's `calendar`: events under each day they cover, every occurrence of a yearly one, the members' birthdays; one form for new and edit, which refuses an end before its start; an all-day event is written as the UTC midnights of its days. A switch mirrors the group's calendar into the phone's own (below). |
| Polls | A choice poll and a dates poll with the core's `pollTally` on every option: the count, who, which leads, one's own answer, changed by a tap; a closed poll takes no answer. |
| Money | The pools, the general pool first (`ensureGeneralPool`); a pool's balances as the core computes them (`poolBalances`) and "Settle up" from the payments it suggests; a settled pool can be archived. An expense in the three splits, with what each bears (`splitExpense`) shown before it is saved; a settlement is deleted, never edited. Tickets with a share per person, its holder, where it stands and its file; a transfer changes the holder and the expense's participant together. This phone keeps its own copy of the tickets its person holds, fetched after a sync, so the gate needs no network. |
| Map | Headed "Recommendations": venues by category with comments and reactions, and a position typed as coordinates. A list, no map (below). |
| Members | The members with roles and their profile in the group; who of the others shares their position now, how long ago it was taken and until when, never where (below); an admin changes a role and removes a member, after which the keys are rotated; the devices that can read the group, and removing one's own (a lost phone), after which every group it read gets a new key; in a subgroup, adding someone from the group above; one's own profile; leave. |
| Invite | Role, expiry, uses; the link, its QR (CoreImage's generator), the share sheet, copy. For an admin, as the server allows. |
| Approvals | The pending key requests with the device's code and whether the invite vouches for it; approve, where the invite vouches or the request is a subgroup's (the core is handed back what the screen showed, and says in words when the server offers anything else; a device no invite vouches for is paired, since 2027-01-01). "Pair a device": the other device's QR scanned with the camera (AVFoundation), or its code pasted; the core checks the code against what the server offers and approves, or says in words why not. |
| Group settings | Name, description, picture, how a subgroup is shown, how long messages are kept; the upload quality this phone uses for the group; the export; for an admin, deleting the group for everyone, behind a confirmation. |
| This device | Its code as text, and as the QR the core makes for pairing (`pairingCode`); the upload quality; the export of everything; sign out; deleting the account, behind a confirmation. |

A viewer is offered no write in any section: no composer, no add button,
no tick, no vote, no edit. Edit and delete are offered on one's own
objects; the role is the core's, known without a network.

Media is not a screen: wherever a photo is added, `PhotosPicker` opens (no
permission asked: the app gets only what was picked) or the system camera
where the device has one, and `Media.prepare` runs before the core sees a
byte, by the rules every shell follows (`07-shells.md`, "What every shell
writes the same"). Standard, the default, is 1600 pixels on the long side
and High 2560; both are always written again as JPEG with the orientation
applied. Original is the file as it was picked, whole, and the setting
says so. When a picture was taken goes into the photo at every quality,
read from the picked file before the resize: EXIF `DateTimeOriginal` at
the file's `OffsetTimeOriginal`, in the phone's time zone when it has no
offset, and nothing when it has no date (`Media.takenAt`). The
thumbnail's long side is 320 pixels and it never weighs more than 64 KiB
(written at a lower quality, then smaller, until it fits); a profile
picture is made the same way. The file goes to the core with `attachFile`,
with or without a network: the object is written at once and the next sync
uploads the file before the object that names it. The reference carries
the file's name and media type, and a ticket is opened in Quick Look under
those.

An outage is no error. The app starts on what the phone holds
(`knownSession`, `knownGroups`, `knownMembers`): the person is who last
signed in, the groups and the members are as the phone last heard them,
and the footer says "Offline" and that this is so. What is written waits
in the core's outbox for the next sync. When the first sync that gets
through hears that the session is over, the phone is signed out.

A part of a sync that did not go is read by its kind (`SyncReport.failures`):
one that reached no server (`unreachable`, a part of the server down while
the rest answers) is the same offline state, not an error; any other kind
is said in a line of its own under "Part of the last sync did not go
through", the group by its name (`ErrorText.describe(_:in:)`).

What a sync cannot do alone it says in its report, and the app acts on
that after every sync, whatever woke it (`core/AGENTS.md`, "Wake-ups").
Told once on the groups screen, until dismissed: messages the group's
retention swept, a change that was dropped or is not valid, a write the
server refused for good, with the words the person had written under it
to select or copy (for a note's writing the note's text, which the core
hands beside the bytes only it reads), a known device offering another
key, a file this phone asked for being back or gone. An edit of an object
a newer version of the app wrote is refused before anything is written,
and says to update the app to edit it. Done without a word: a file another device
asks for is put back from this phone's own copy where it has one
(`supplyFile`), which is a ticket its person holds. A download that says
the server no longer keeps the file asks the group's other devices for it
(`requestFile`), and the photo or ticket says that.

The calendar mirror is the one place the app writes outside itself. Behind
its switch and the system's permission (`NSCalendarsFullAccessUsageDescription`)
the app keeps one calendar per group in the phone's own (EventKit), named
after the group, holding a copy of each entry the core's `calendar`
answers from a month back to a year ahead, and nothing else; it follows
the group after every sync and is removed whole when the switch goes off.
The seam is `DeviceCalendar` (`platform/CalendarMirror.swift`), in memory
for the tests.

Live location (`08-map.md`, "Live location"; F99) is the one thing the app
does in the background by itself. From a group's menu the person shares
this phone's position there for 15 minutes, an hour or 8 hours (the core's
`shareLocation`); asked again it moves the end. The first share asks for
When In Use (`NSLocationWhenInUseUsageDescription` says what is shared,
with whom and for how long), and nothing more is ever asked for. While any
share runs, every screen ends in a notice naming the group and the time it
ends, with a Stop for each, and `CLLocationManager` runs with updates in
the background allowed (the `location` background mode; the system shows
its indicator); every position goes to the core (`locationFix`), which
decides what is written, at most once a minute and only after 50 metres,
so nothing here filters or counts. A written position is sent by a sync
at once. The positioning stops when the core's `sharing()` is empty: after
a Stop, when a position or a sync reports the share ended (`ended`,
`sharingEnded`), at the end itself (a wait for the nearest end syncs and
looks again), after leaving a group or losing the right to write in it,
and before a sign-out, which first takes the positions down (the core's
`logout` ends every share too; the shell's stop and sync make the delete
go at once). A permission refused, or taken back in
Settings while sharing, leaves nothing shared and the notice says why.
The members screen lists the others who share, from `liveLocations`. The
seam is `PositionSource` (`platform/Positioning.swift`): `CoreLocationPositions`
on the phone, `MemoryPositionSource` in the tests; `PositionSharing` is
the model over it, held by `AppModel.positions`.

The export hands the core's bundle (`exportGroup`, `exportAll`: a ZIP of
values and thumbnails) to the system's share sheet as a file under the
core's name, and removes the copy when the sheet closes.

## What it does not do

- **No map.** It is step 4 of the plan (`07-shells.md`, "Order") and waits
  for the project's own tiles. Until then the Map section is a list by
  decision: every embedded map fetches tiles, and whoever serves them sees
  the area a device looks at, MapKit included. For the same reason the
  members' live positions are text, who, how long ago and until when, and
  never coordinates or a link to another maps app; the pins come with the
  map.
- **No push arrives** on this build (below): the foreground sync and the
  timer carry it.
- **No copy of a full-size photo is kept.** It is fetched when it is
  looked at. So this phone puts a ticket back for a device that asks, never
  a photo; a photo the server let go comes back from another shell's copy
  or not at all.
- **The export has no full-size files**: it is what the core holds
  (`core/AGENTS.md`, "Still to come").
- **Reactions are counted on posts only**, where the core's timeline entry
  carries the counts; under a photo or a recommendation each reaction is
  listed with who gave it.
- **Signing and a device build** (below, "Waits on a person").

## Layout

| Path | What |
|---|---|
| `BUILD.bazel`, `Info.plist`, `app.entitlements` | `//ios:app`, the `ios_application` for the simulator: bundle id `nl.deappje.app`, iOS 17.0 and up, the `deappje://` URL scheme, the `remote-notification` and `location` background modes and the usage descriptions. The entitlements name the application identifier under a placeholder team prefix, which the simulator's Keychain requires of a process (`-34018` without it). |
| `defs.bzl` | `IOS_ONLY` (every target here is iOS-only and behind `--//:apps`), `deployment_swift` (the environment's base URL as Swift), `host_files` (host-generated bindings as an iOS build's inputs), `ios_test` (a testonly module and its `ios_unit_test`). |
| `core/` | `DeappjeCore`: the UniFFI Swift bindings `//core:bindings_swift` generates from the host build, over the C header (module `deappje_coreFFI`) and `//core:core_ios`, the Rust static library for whichever iOS platform rules_apple's transition selects. |
| `shell/` | `DeappjeShell`: the six seams the core takes from the platform (`core/src/shell.rs`, `transport.rs`). |
| `application/` | `DeappjeApp`: the app as a library. `AppModel` (the session, the groups, the approvals, the sync schedule, the offline state), `WakeUp` and `WakeUpDispatcher` (a push's reason to the core call it names), `AppDelegate` (push), and under `models/` one observable model per screen over `GroupContext` and `SectionModel`, under `screens/` the SwiftUI views that draw them, under `media/` the picker, the camera, the resize, the thumbnail, the QR generator and what this device keeps for itself (the upload quality, the tickets its person holds, the groups that are gone), under `platform/` what only the phone has beyond the six seams: its own calendar behind `DeviceCalendar` (EventKit), its positioning behind `PositionSource` (CoreLocation) with the live location model over it, the export's file and share sheet, the QR scanner (AVFoundation). `entry/` is `//ios/application:entry`, the `@main` alone. `Deployment.swift` is generated. |
| `tests/` | One `ios_unit_test` per seam, the end-to-end run over the core's in-memory server, the app's model over the same, and the feature suite (below); the two Keychain tests run inside `tests/host`, an empty app with the same kind of entitlements, one at a time, under rules_apple's legacy runner (see below). `tests/preview` is the screens over the in-memory server, to look at; `tests/ui` drives them (XCUITest). |

## The seams

| Seam | Implementation |
|---|---|
| `Random` | `SecureRandom`: `SecRandomCopyBytes`. |
| `Clock` | `SystemClock`: `Date`, milliseconds since the epoch. |
| `Secrets` | `KeychainSecrets`: generic-password items, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, service `nl.deappje.app`, one item per name under the `secret.` account prefix. |
| `DeviceKey` | `KeychainDeviceKey`: X25519 with CryptoKit (`Curve25519.KeyAgreement`). The Secure Enclave does P-256 only and cannot hold an X25519 key, so the private half is a Keychain item (this device only, after first unlock) loaded for the length of one Diffie-Hellman step; the object holds the public half. `SoftwareDeviceKey` is the same over a key in memory (tests). |
| `Storage` | `FileStorage`: one file per key under `Application Support/deappje/store`, atomic writes, `completeFileProtectionUntilFirstUserAuthentication`, key to file name by percent-encoding. |
| `Transport` | `URLSessionTransport`: an ephemeral URLSession, no cookies, no cache; response header names lowercased; a network failure is `TransportError.Network`. |

## Build, test, run

Everything here is behind `--//:apps` and needs Xcode (the simulator SDK
and an iOS simulator runtime; `xcodebuild -downloadPlatform iOS` fetches
one). With the flag off, `bazel test //...` skips all of it.

```sh
# The simulator app (preview environment); bazel-bin/ios/app.ipa holds deappje.app
bazel build --//:apps //ios:app
# Against the live environment (what apps.yaml builds on main)
bazel build --//:apps --//:environment=live //ios:app

# Every test, on the simulator
bazel test --//:apps //ios/...
# One of them; --ios_simulator_device / --ios_simulator_version pick the simulator
bazel test --//:apps //ios/tests:feature_screens_test

# Install and launch on a booted simulator
xcrun simctl boot "iPhone 17 Pro"
unzip -o bazel-bin/ios/app.ipa -d /tmp/deappje-app
xcrun simctl install booted /tmp/deappje-app/Payload/deappje.app
xcrun simctl launch booted nl.deappje.app
```

The two Keychain tests (`secrets_test`, `device_key_test`) need a process
with an application identifier, so they run inside `tests/host`. They use
rules_apple's legacy runner (Google's xctestrunner, `tests/BUILD.bazel`
`keychain_runner`), which installs the host for real: the default
xctestrun runner has `xcodebuild` register the host at its own path, and
the simulator's securityd then sees none of its entitlements (`-34018`,
"Client has neither application-identifier nor keychain-access-groups
entitlements"). Signing the entitlements into the ad-hoc signature is no
way out: AMFI refuses to launch an ad-hoc binary with restricted
entitlements. The runner's device type (`iPhone 17`) must exist in the
installed runtime; `--ios_simulator_device` and `--ios_simulator_version`
steer the other tests.

If the installed simulator runtime is newer than Xcode's SDK (an
`xcodebuild -downloadPlatform iOS` fetches the newest), the default runner
finds "no matching runtimes": `xcrun simctl runtime match set
iphoneos<sdk> <runtime build>` maps the SDK to it.

The base URL comes from `environments.bzl` through the `//:environment`
flag (`preview` by default, `live`), never from a Swift source: `ios/application`
generates `Deployment.swift` from it.

## The feature suite

`docs/01-deappje/03-testing.md`, "Feature suites": the scenarios every
shell carries, each a test named by its F number (`testF07JoinByInvite`),
over the core's in-memory `ModelServer` with the seams in memory
(`tests/support/World.swift`) and nothing mocked in the core. Every
`ios_unit_test` boots the simulator, so they share three targets:

| Target | Scenarios |
|---|---|
| `feature_core_test` | Session and device F01-F05, groups and membership F06-F12, a second device, history and the window F13-F17. |
| `feature_objects_test` | Every object type F20-F34 (F35 is skipped by the document's own rule), conflicts F40-F43. |
| `feature_screens_test` | The wake-up dispatcher F50; the screens F60-F69 and F80-F88, each against the model its view draws from (F88's resize and thumbnail budget run over a fixed image the test draws); what the core derives, as the screens show it, F70-F79 and F89 (the timeline, the calendar and its mirror, balances, tallies, unread counts, the retention sweep, the export, pairing by a scanned code, devices, deleting and adding, groups that are gone); the core's second round as the app uses it: parts of the server down F18, as last heard F19, files and who sends them F36, a file the server let go F37, a note session F38, one section's objects F39, a refused write F44, an offline start F52, a member who left F53, the general pool F54, a file attached offline F55; the typed sync failures in words and the sign-in service away; live location F99, with the positioning in memory (`MemoryPositionSource`) and the world's clock. |

A screen scenario asserts on the model, not on pixels: the views hold no
state of their own beyond what is being typed. A test that needs the
server away takes it away at the model server (`setOffline`,
`setOutageOf(part:)`), never with a double of its own.

## Looking at the screens

`//ios/tests:preview` is the same screens over the core's in-memory server
with a seeded group (three members, one of them a viewer, something in
every section, a second device waiting for approval): no network, no
sign-in, no account. Testonly, never shipped.

```sh
bazel build --//:apps //ios/tests:preview
unzip -o bazel-bin/ios/tests/preview.ipa -d /tmp/deappje-preview
xcrun simctl install booted /tmp/deappje-preview/Payload/preview.app
xcrun simctl launch booted nl.deappje.preview                    # the groups list
xcrun simctl launch booted nl.deappje.preview -section money     # a section of the group
xcrun simctl launch booted nl.deappje.preview -screen tickets    # a screen a tap leads to
xcrun simctl launch booted nl.deappje.preview -section lists -as viewer
xcrun simctl launch booted nl.deappje.preview -state offline     # started with the server away
```

```sh
xcrun simctl launch booted nl.deappje.preview -screen members -state sharing
xcrun simctl launch booted nl.deappje.preview -section chat -watch yes
xcrun simctl location booted set 52.3731,4.8922                  # where the simulator is
```

`-section` takes `timeline`, `chat`, `photos`, `lists`, `notes`, `calendar`,
`polls`, `money`, `places`; `-screen` takes `album`, `photo`, `note`,
`pool`, `expense`, `tickets`, `venue`, `members`, `invite`, `settings`,
`device`, `approvals`, `mirror` (`tests/preview/PreviewScreens.swift`;
`mirror` writes the seeded calendar into the simulator's own through
EventKit, reads it back and removes it). `-as viewer` signs in as the
member who only reads. `-state offline` starts the app again with no
server to ask; `-state refused` has the server refuse what was written
while away, so the groups list tells it; `-state sharing` has Bob share
his position, so the members screen lists it. The preview's positioning is
the simulator's (`xcrun simctl location`), and once seeded its core's clock
follows the simulator's, so a share ends on time; `-watch yes` adds a line
on top saying how many positions this phone handed to its core and which
of them Bob's phone has, which is how a moved location is seen to arrive.

`//ios/tests:forms_ui_test` drives the preview with XCUITest: it opens
every form and sheet, fills it in, saves it and looks for what it wrote;
goes through every section as a viewer; opens the share sheet on an export
and Quick Look on a ticket; types into a note across a save; starts
without a server; shares the location (the permission asked, the notice
on several screens and in the background, the stop), refuses it, and
lists Bob's; and leaves a screenshot of every step. Move the simulated
location while it shares (`xcrun simctl location <device> set`, on the
`BAZEL_TEST_` simulator it boots) to see a newer position reach Bob. It is tagged
`manual` (it taps through a simulator for some minutes), so `//ios/...`
does not run it:

```sh
bazel test --//:apps //ios/tests:forms_ui_test \
    --test_env=DEAPPJE_SCREENSHOTS=/tmp/deappje-shots --test_output=errors
# one of them
bazel test --//:apps //ios/tests:forms_ui_test --test_filter=FormsUITests/testThePollForm
```

**Emoji on the simulator.** On the iOS 26.3 simulator runtime (23D8133)
every emoji draws as a boxed question mark: in this app's reactions, in a
stock simulator's own menus, and in a bare XCTest that draws U+1F44D with
UIKit and nothing of this app. CoreText maps the scalar to Apple Color
Emoji's placeholder glyph although the font file is in the runtime. It is
the runtime, not the app; what a reaction looks like is a phone's to show.

## Sign-in, sync and push

Sign in opens Basable's login in an `ASWebAuthenticationSession`; it comes
back to `deappje://login?code=...`, and the core exchanges the code for the
session token (`core/src/kratos.rs`). A sign-in service nobody answers
(`Api` with `unavailable`, from the network or a proxy) is said as that,
with "Try again", and never as a failed sign-in: the retry asks about the
kept session again where that was the question, and starts the sign-in
otherwise. After sign-in the app registers the
device (`ios`), asks for a push token and syncs: at once on every
activation, then every 30 s while active, and on a silent push
(`core/AGENTS.md`, "Wake-ups": `head`, `keys`, `rotate`, `history` sync;
`key_request` refreshes the approvals; `history_ready` is handed to the
core, then a sync; an unknown reason is ignored, a payload its reason
cannot use is ignored and logged). The approvals list is refreshed on every
activation as well, since no sync lists it. At a launch without the server
the device registers, and the session is asked again, with the first sync
that gets through.

The app delegate owns the app's model, because a silent push can launch
the app in the background, where no scene and so no SwiftUI view comes up:
its background notification entry
(`application(_:didReceiveRemoteNotification:)`) waits for the launch's
restore of the session and hands the push to `WakeUpDispatcher`. The token
APNs gives goes to the core as `apns` (`setPushToken`), is asked for at
every signed-in launch and cleared at sign-out.

**No push arrives yet.** The build carries no `aps-environment`
entitlement: that takes a provisioning profile, which does not exist. On
the simulator's ad-hoc build `registerForRemoteNotifications` answers "no
valid aps-environment entitlement string found for application"; the app
notes it in the log and runs on, carried by the foreground sync and the
timer. For the same reason `xcrun simctl push` does not reach the delegate
on this build; the entry is tested through `AppDelegate.received(userInfo:)`
(F50).

## Waits on a person

Not code, and nothing above is blocked on it (`07-shells.md`, "Waits on a
person"; `05-deployment.md` leaves the store setup for later, by hand):

- An Apple Developer account and an App Store Connect record for
  `nl.deappje.app`.
- Signing for a device build: a development or distribution certificate and
  a provisioning profile (`ios_application`'s `provisioning_profile`), and
  `app.entitlements` rewritten for it: `$(AppIdentifierPrefix)` in place of
  the placeholder team prefix (rules_apple substitutes it from the profile)
  and `aps-environment` added, which is what turns push on. The simulator
  build here is ad-hoc signed.
- An APNs key: it and the bundle id go to `device`'s push secrets
  (`02-device.md`, "Implementation record").
- The signing material as GitHub secrets, and a TestFlight upload on
  `main` in `apps.yaml`.
- Opening an invite straight from its `https://` link (a universal link)
  needs the associated-domains entitlement, so the profile again, and an
  `apple-app-site-association` file served by the deployment. Until then a
  pasted link and `deappje://join/...` work.
- Sign in with Apple: App Store guideline 4.8 requires it once an app
  offers a third-party login, and Sign in with Basable is one. That is a
  store question for the submission (Kratos gets an Apple OIDC provider,
  the app a second button), not a change to this shell's shape.
- An app icon and a launch screen beyond the empty `UILaunchScreen`.
- A look at the app on a phone. Everything here ran on the simulator: the
  camera (a photo taken, a device's QR scanned: the simulator has none, and
  the scanner then offers the pasted code only), a real push, the share
  sheet's targets, the calendar mirror in the person's real calendar, and
  what an emoji looks like (above) are a device's.
