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
| Groups | The groups, subgroups under their parent; a new group; a join by a pasted link, or by one the system opens the app with (`deappje://join/...`); a group this device has no key of yet in its waiting state. |
| Group | The title, under it the scrolling bar of the nine sections; the group's menu leads to Members, Invite, Group settings and a new subgroup. |
| Timeline | Posts newest first with their photos, each member's reaction and the comments; a composer for text and photos; edit and delete on one's own. |
| Chat | Messages oldest first; a reply quotes the start of what it answers; photos; edit and delete on one's own. |
| Photos | Albums as tiles with the cover each names; an album's photos; a photo full size (fetched and decrypted by the core) with caption, comments, reactions; "Use as album cover". |
| Lists | Todo lists; items in `pos` order with a tick, who it is for, when it is due; a drag (or "Move up" / "Move down" with VoiceOver) is one edit of `pos`. |
| Notes | Notes by title; the editor, saved a moment after the typing stops, before every sync and on leaving. |
| Calendar | Events under the day each starts on; one form for new and edit, which refuses an end before its start. |
| Polls | A choice poll and a dates poll; one's own answer on every option, changed by a tap; who has voted. |
| Money | The pools, the general pool first; a pool's expenses in the three splits and its settlements as they were entered; a settlement is deleted, never edited; tickets with a share per person, its holder, where it stands and its file. This phone keeps its own copy of the tickets its person holds, fetched after a sync, so the gate needs no network. |
| Places | Venues by category with comments and reactions. A list, no map (below). |
| Members | The members with roles and their profile in the group; an admin changes a role and removes a member, after which the keys are rotated; one's own profile; leave. |
| Invite | Role, expiry, uses; the link, its QR (CoreImage's generator), the share sheet, copy. For an admin, as the server allows. |
| Approvals | The pending key requests with the device's code and whether the invite vouches for it; approve. |
| Group settings | Name, description, picture, how a subgroup is shown, how long messages are kept; the upload quality this phone uses for the group. |
| This device | Its code as text and as a QR; the upload quality; sign out. |

Media is not a screen: wherever a photo is added, `PhotosPicker` opens (no
permission asked: the app gets only what was picked) or the system camera
where the device has one, and `Media.prepare` runs before the core sees a
byte: the picture scaled to the upload quality (Standard 1600 pixels on the
long side, High 2560, Original size; a JPEG or PNG already within the
bounds goes untouched, anything else leaves as JPEG so every shell can show
it), its EXIF orientation applied, and a thumbnail whose long side is 320
pixels and which never weighs more than 64 KiB (written at a lower quality,
then smaller, until it fits). The file then goes up and comes down through
the core's `uploadFile` and `downloadFile`.

An outage is no error: the screens say "Offline", keep showing what the
phone holds, and what is written waits in the core's outbox for the next
sync.

## What it does not do yet

**The second pass** (`07-shells.md`, "Order", step 3), which waits for the
core's derivations and is not started here. A shell never derives, so each
of these screens shows what was entered and nothing computed from it:

- Timeline: posts only. The group's other activity ("Anna added 12 photos
  to Summer") is the core's timeline projection.
- Calendar: no member birthdays, and a yearly event stands on the day it
  was made for, not on each year. No mirror into the phone's calendar
  (EventKit) yet.
- Polls: no tally. Money: no balances, no "settle up". No unread counts.
- Chat: messages older than the group's retention are not swept (the
  core's sweep).
- Approvals: no scan of a device's QR. This device's QR says its code and
  nothing else; what a pairing QR says is the core's.
- No export.

**Places has no map, by decision**: every embedded map fetches tiles, and
whoever serves them sees the area a device looks at, MapKit included
(`07-shells.md`). A venue's position, where another shell wrote one, is
kept through an edit and not shown.

**Known limits of this pass**, each a call the core does not have yet:

- A photo is not written offline. `uploadFile` needs the server, so a post
  or message with a photo fails with "No connection to the server" and is
  taken back out of the outbox whole; text alone waits for the next sync.
- The app does not open without the server the first time after a launch:
  the core learns who is signed in from `restoreSession`, which asks the
  server.
- The note editor hands the core the whole text (`saveNote`), which the
  core compares with the note as it holds it at that moment. The editor
  therefore saves before every sync and takes the core's text after one;
  what is typed during the half second a sync takes can be replaced by the
  merged text.
- After a member leaves on their own, nothing mints a new key: the
  `rotate` wake-up maps to `sync` (`core/AGENTS.md`), and `sync` does not
  rotate. An admin's removal rotates at once, from the Members screen.

## Layout

| Path | What |
|---|---|
| `BUILD.bazel`, `Info.plist`, `app.entitlements` | `//ios:app`, the `ios_application` for the simulator: bundle id `nl.deappje.app`, iOS 17.0 and up, the `deappje://` URL scheme, `remote-notification` background mode. The entitlements name the application identifier under a placeholder team prefix, which the simulator's Keychain requires of a process (`-34018` without it). |
| `defs.bzl` | `IOS_ONLY` (every target here is iOS-only and behind `--//:apps`), `deployment_swift` (the environment's base URL as Swift), `host_files` (host-generated bindings as an iOS build's inputs), `ios_test` (a testonly module and its `ios_unit_test`). |
| `core/` | `DeappjeCore`: the UniFFI Swift bindings `//core:bindings_swift` generates from the host build, over the C header (module `deappje_coreFFI`) and `//core:core_ios`, the Rust static library for whichever iOS platform rules_apple's transition selects. |
| `shell/` | `DeappjeShell`: the six seams the core takes from the platform (`core/src/shell.rs`, `transport.rs`). |
| `application/` | `DeappjeApp`: the app as a library. `AppModel` (the session, the groups, the approvals, the sync schedule, the offline state), `WakeUp` and `WakeUpDispatcher` (a push's reason to the core call it names), `AppDelegate` (push), and under `models/` one observable model per screen over `GroupContext` and `SectionModel`, under `screens/` the SwiftUI views that draw them, under `media/` the picker, the camera, the resize, the thumbnail, the QR generator and what this device keeps for itself (the upload quality, the tickets its person holds). `entry/` is `//ios/application:entry`, the `@main` alone. `Deployment.swift` is generated. |
| `tests/` | One `ios_unit_test` per seam, the end-to-end run over the core's in-memory server, the app's model over the same, and the feature suite (below); the two Keychain tests run inside `tests/host`, an empty app with the same kind of entitlements, one at a time, under rules_apple's legacy runner (see below). `tests/preview` is the screens over the in-memory server, to look at. |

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
| `feature_screens_test` | The wake-up dispatcher F50; the screens F60-F69 and F80-F88, each against the model its view draws from. F88's resize and thumbnail budget run over a fixed image the test draws. |

A screen scenario asserts on the model, not on pixels: the views hold no
state of their own beyond what is being typed.

## Looking at the screens

`//ios/tests:preview` is the same screens over the core's in-memory server
with a seeded group (two members, something in every section): no network,
no sign-in, no account. Testonly, never shipped.

```sh
bazel build --//:apps //ios/tests:preview
unzip -o bazel-bin/ios/tests/preview.ipa -d /tmp/deappje-preview
xcrun simctl install booted /tmp/deappje-preview/Payload/preview.app
xcrun simctl launch booted nl.deappje.preview                    # the groups list
xcrun simctl launch booted nl.deappje.preview -section money     # a section of the group
xcrun simctl launch booted nl.deappje.preview -screen tickets    # a screen a tap leads to
```

`-section` takes `timeline`, `chat`, `photos`, `lists`, `notes`, `calendar`,
`polls`, `money`, `places`; `-screen` takes `album`, `photo`, `note`,
`pool`, `expense`, `tickets`, `venue`, `members`, `invite`, `settings`,
`device` (`tests/preview/PreviewScreens.swift`).

## Sign-in, sync and push

Sign in opens Basable's login in an `ASWebAuthenticationSession`; it comes
back to `deappje://login?code=...`, and the core exchanges the code for the
session token (`core/src/kratos.rs`). After sign-in the app registers the
device (`ios`), asks for a push token and syncs: at once on every
activation, then every 30 s while active, and on a silent push
(`core/AGENTS.md`, "Wake-ups": `head`, `keys`, `rotate`, `history` sync;
`key_request` refreshes the approvals; `history_ready` is handed to the
core, then a sync; an unknown reason is ignored, a payload its reason
cannot use is ignored and logged). The approvals list is refreshed on every
activation as well, since no sync lists it.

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
  camera, a real push and the share sheet's targets are a device's.
