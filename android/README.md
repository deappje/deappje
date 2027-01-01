# The Android app

Kotlin and Jetpack Compose over the shared Rust core, bound through UniFFI
(`docs/01-deappje/05-deployment.md`, "The apps"; `core/AGENTS.md` for the
core and its seams; `docs/01-deappje/07-shells.md` for what every shell
shows and writes the same). The shell renders what the core answers and
does what only the platform can: the browser for the sign-in, the Keystore
for the keys, files for the store, OkHttp for the network, the photo picker
and the camera, the phone's calendar, the share sheet, push, the phone's
positioning. It never
parses an object value, never holds a group key, never calls the server
itself, and never derives: balances, tallies, the calendar with its
birthdays, the timeline's activity, what is unread, an export and what a
pairing QR says are the core's answers, drawn as they come, and so are
which fixes of the phone's position are written and when a share ends.

## What the app does

The screens of the screen map (`07-shells.md`), by the same names:

| Screen | What is there |
|---|---|
| Sign in | The one button; the sign-in runs in a Custom Tab and returns to `deappje://auth`. |
| Groups | The groups, subgroups under their parent, each with how much is new in it (`unreadCounts`); create; join by a pasted link, or by a link the phone was asked to open; a group without keys in its waiting state; a group that is gone on the server and still held here, to export or forget; the sync indicator. |
| Group | The title, and under it the nine sections as a scrolling bar in the fixed order, each with its unread count; Members, Invite and Group settings from "More". A section shown is marked seen (`markSeen`). |
| Timeline | Posts newest first with their photos, reactions and comments, interleaved with the activity the core folds from the other sections (`timeline`), each line leading to what it is about; compose text and photos; edit and delete on one's own. |
| Chat | Messages oldest first; a reply in its thread with the start of what it answers; photos; edit and delete on one's own. A subgroup that is a side chat is listed here, and is a chat alone when opened. |
| Photos | Albums with their covers (a placeholder when there is none); an album's photos; a photo full size with caption, comments and reactions; make it the cover. A photo opens the same way from a post or a message. |
| Lists | Todo lists; items in `pos` order with tick, assignee and due date; move up and down. |
| Notes | Notes by title; the editor, which saves through the core's note sessions (below). |
| Calendar | The month as the core derives it (`calendar`): events, members' birthdays, a yearly event in every year; create and edit in a form that refuses an end before its start, with a position as typed coordinates; a switch that mirrors the group's calendar into the phone's own. |
| Polls | A choice poll and a dates poll with the tally and the lead as the core counts them (`pollTally`), who answered and who has not; one's own answer, and changing it. |
| Money | The pools, the general pool first (the core writes it, `ensureGeneralPool`); a pool's balances and who pays whom (`poolBalances`), "Settle up" recording the transfers the core proposes; an expense in the three splits with each one's share as the core splits it (`splitExpense`, live in the form); settlements (deleted, never edited); a ticket expense's shares, each with its file, handed over to another member; archive a pool that is even. |
| Map | The ninth section. Until the map itself (step 4 of the plan) it holds the list headed Recommendations: venues by category with comments and reactions, a position as typed coordinates. The members' live positions are on Members meanwhile. |
| Members | Members with roles; an admin changes a role and removes a member, after which the keys are rotated; one's own profile; who shares their position, how long ago it was taken and until when (never where); sharing one's own for 15 minutes, an hour or 8 hours, moving its end and stopping it; the devices that hold the group's keys, with removing another device of one's own; in a subgroup, adding a member of the parent; leave; an admin deletes the group. |
| Invite | An admin's: role, expiry, uses; the link, its QR, the share sheet or the clipboard. |
| Approvals | Pending key requests, each saying whose device asks, its code and whether the invite vouches for it; approve, where the invite vouches or the request is a subgroup's (the core is handed back what the screen showed, and says in words when the server offers anything else). A device no invite vouches for is approved by scanning the square on its This device page with the camera, or by pasting its code (`approvePairing`): the code carries a secret of that device, under which its keys are sealed (`docs/01-deappje/02-device.md`, 2027-01-01). |
| Group settings | Name, description, picture, message retention, a subgroup's kind; the upload quality for this group on this phone; export this group; a new subgroup. |
| This device | The device's code and the QR of what the core says pairs it (`pairingCode`), where its key lives, the default upload quality, export everything, sign out, delete the account. |

A viewer is offered no write in any section; edit and delete are on one's
own posts, comments and messages only; an invite is an admin's to make.

**Offline.** The app opens on what the phone holds: who is signed in, the
groups with the caller's role and the members are asked of the core, which
answers from the server when it can be reached and from what it last said
when it cannot (`knownSession`, `knownGroups`, `knownMembers`). The sync
indicator then says that what is shown is not fresh; writes go into the
outbox and show as sending. A viewer is a viewer offline too. The device
registers before the first sync that reaches the server, once per run.
A sync's failures are read by kind (`SyncReport.failures`): a part of the
server out of reach (the relay, the device service, the bucket) is the
same offline state and no error; a server that failed, a refusal, a key
this phone does not hold yet and anything else are said in plain words
with the group they were for.

**Signing in.** A sign-in service nobody answers for (`Api` with
`unavailable` from `startLogin`, `finishLogin`, `knownSession`) is no
failed login: the sign-in screen says it cannot be reached and offers to
try that step again. A sync the server refuses as unauthenticated asks the
sign-in service whether the session ended; while that service cannot be
reached nobody can say so, and the phone stays signed in on what it holds,
offline, until it answers.

**Media** is not a screen: wherever a photo is attached the system photo
picker or the camera hands over the file, the shell resizes it to the
upload quality and makes the thumbnail (at most 64 KiB, 320 pixels on its
longer edge), reads when it was taken from the file, and hands it to the
core with `attachFile`, which needs no network: the next sync uploads the
file before the object that names it. The upload qualities are the shells'
shared ones: Standard (1600 px, the default) and High (2560 px), each a
JPEG re-encode that also drops the camera's metadata, and Original (the
file as picked, metadata and all). The phone has a default and a group can
have its own on this phone. The reference that goes into the object carries
the file's name and media type (a JPEG after a resize, the picked file's
own for the original), and a viewer app is handed a ticket's file under
them.

**Kept files.** The phone keeps the files it attached and the ones it
fetched to show, as they are, in a directory beside the store (in the app's
no-backup directory, like the store itself; gone with the group when it is
left or forgotten, and with the account), each under the hash its
reference names, so a slot's replaced file is never shown for the new one.
A photo or a ticket seen once opens without a network. The bucket keeps a file four weeks: a download
that finds it gone asks the group for it (`requestFile`) and says so; a
sync that names a file another phone wants supplies it from here
(`supplyFile`); a sync that says a file is back fetches it again for the
photo on the screen.

**Notes.** The editor opens a note session (`openNote`) and saves from it
(`saveNoteSession`) when the person asks, on leaving, and before and after
every sync. A save that comes back with another device's writing merged in
is taken when the editor still holds what was sent; when the person typed
on while the save ran, theirs stays, the old session stands and the next
save sends only what is new. Nothing typed is replaced and nothing another
device wrote is deleted.

**Refused writes.** What a sync says the server refused for good
(`writesRefused`) is undone on the phone and told once, in a dialog: what
it was, the words that did not go (to select and copy; for a note's
writing the note's text, `RefusedWrite.text`), and the server's reason.
The phone keeps the list until it is seen. An edit of an object a newer
version of the app wrote is refused by the core before the outbox and
said as that, with the app to update.

**Live location** (`docs/01-deappje/08-map.md`, "Live location"). From a
group's Members page the person shares their position for 15 minutes, an
hour or 8 hours, told first what goes to whom for how long; then the
phone asks for its location (and, on Android 13 and later, for the
notification that says sharing is on). Without the location nothing is
shared, and the notice says why and where to change it; with the location
switched off, it says that. While anything is shared every screen has a
notice naming the group or groups and the end, each with a Stop. The
positions come from the platform's `LocationManager`, its GPS and network
providers, in a foreground service of type location (`location/`) with a
notification of its own and a Stop; not Google's fused provider, and
nothing of Play services (L9). The service is started while the app is in
view, so the while-in-use permission is all it takes, and it goes on
behind the screen. Every fix goes to `locationFix`: the minute and the 50
metres are the core's, so the platform is asked for no interval or
distance of its own, and what the core wrote or ended is synced at once.
The service stops when `sharing()` is empty: after a Stop, when a fix or a
sync says a share ended (`ended`, `sharingEnded`, said once), at the first
end among the shares (its own timer asks the model to refresh), and on
signing out, which stops every share. Until the map the others'
positions are words on the Members page from `liveLocations`: who shares,
how long ago their position was taken and until when; never the
coordinates and never a link to another maps app. Sharing is this
phone's: another device of the same person neither shows the notice nor
writes.

**After a sync.** A group that is gone (deleted, or the person removed) is
said, stays on the groups list with what the phone holds, and can be
exported or forgotten (`forgetGroup`); chat messages older than the group
keeps them are said to be gone.

**The calendar mirror** writes what the core derives for a group, a month
back to a year ahead, into a local calendar of the app's own in the phone's
calendar provider, keyed by the core's entry key, and removes what left
it; switching it off removes the calendar. It asks for the calendar
permission when it is switched on.

**Export** hands the file the core makes (`exportGroup`, `exportAll`) to
the share sheet.

**Push**: a Firebase data message reaches `PushService`, which hands its
string map to the wake-up dispatcher (`core/AGENTS.md`, "Wake-ups"). The
token source is Firebase's when the build was given a Firebase project,
`NoPush` otherwise; see "Push" below.

## What it does not do yet

- **The map** of the Map section and **the pins** of live positions:
  step 4 of the plan, waiting on the tiles. A venue's position is typed as
  coordinates meanwhile, and live positions are words on Members.
- **A share that outlives the process**: the system may end the app
  behind the screen while it shares; the core keeps the share, and the
  service starts again the next time the app is in view. Meanwhile no fix
  is taken. The core ends the share at its end either way.
- **Push with a real Firebase project**: the code path is there and is
  off without the four build flags.
- **Who ticked or edited** something is not said where the core does not
  say it (a ticked todo has no actor in the timeline).
- **Downloads have no quality setting**: a photo's file is fetched as it
  was uploaded.
- The camera scan was looked at on the emulator (its camera is a made-up
  room): reading a square is tested on the host, through the same decoder,
  not with a second phone held up to the first.

## Still by hand

- **Store setup**: the Play Console app, the upload key and its keystore as
  GitHub secrets, an internal-track upload from `main`. The APK apps.yaml
  uploads is debug-signed with the rules' key.
- **Push**: a Firebase project with an Android app `com.deappje.android`,
  and its four values given to the build (below) in apps.yaml; the server
  side is `nanoservices/device` with its FCM secret.
- **Opening an invite link in the app**: Android hands a web link to an app
  only once the site vouches for it, so the environment has to serve
  `/.well-known/assetlinks.json` naming `com.deappje.android` and the
  signing key's SHA-256. Until then a link opens in the browser and is
  pasted into the app.
- **An icon** and a launcher theme of the app's own.
- **A walk on a real phone**: the scan between two phones, the camera for
  a photo, the mirror as the phone's own calendar app shows it, and a
  position shared for hours in a pocket (the battery, the system ending
  the app behind the screen, a phone with only the network provider). The
  emulator has the preview's screens, a made-up camera, a GPS moved by
  hand and no second device.

## What is where

| Path | What |
|---|---|
| `BUILD.bazel` | The bindings (compiled for the phone and for the host tests), the seams, the model, the app, the APK, the tests. Every target is behind `--//:apps`. |
| `ndk.bzl` | A module extension around rules_android_ndk's repository: the NDK when `ANDROID_NDK_HOME` is set, an empty repository otherwise, so the server's `bazel test //...` never needs one. |
| `environment.bzl` | `Environment.kt`, generated from the root `environments.bzl` by `--//:environment` (`preview` by default, `live` from apps.yaml on main), and the host of an invite link for the manifest. The base URL is never typed in Kotlin. |
| `firebase.bzl` | `FirebaseConfig.kt`, generated from the four `--//android:firebase_*` flags. |
| `maven_app_install.json`, `maven_host_install.json` | The pinned Maven graphs of the app and of the host tests (`MODULE.bazel`, the `# --- android/ ---` block). |
| `src/main/kotlin/com/deappje/android/shell/` | The six seams in plain Kotlin, no Android API: `SecureRandomSource`, `SystemClock`, `FileStorage`, `EncryptedFileSecrets`, `SoftwareDeviceKey` with `X25519`, `OkHttpTransport`; and the shell's own two: `FilePreferences`, its settings file, and `DirectoryFiles`, the files the phone keeps. The same sources are compiled for the host tests. |
| `src/main/kotlin/com/deappje/android/model/` | `AppModel`: the screens' state and every call into the core, in plain Kotlin with no Android and no Compose in it. One file per section holds its rows, how they are read from what the core answers, and its writes; `Files` (attaching, fetching, expired files), `Refused`, `Gone`, `Export`, `Pairing`, `Invite` (the QR, drawn and read with ZXing) and `Sharing` (live location, with the `Positioning` seam and its memory stand-in) the rest. `WakeUps` is the push dispatcher, `Media` the resize arithmetic and the thumbnail's budget. The same sources are compiled for the host tests. |
| `src/main/kotlin/com/deappje/android/ui/` | `MainActivity` (the Custom Tab, the `deappje://auth` return, an opened invite link, the foreground sync loop) and the Compose screens, which draw the model's state and turn a tap into one of its calls. |
| `src/main/kotlin/com/deappje/android/media/` | The platform's side of media: `BitmapCodec` (decode, orient, scale, JPEG, when a photo was taken), the photo picker and the camera, the document picker, handing a file to a viewer or the share sheet, and `QrScanner` (Camera2 frames into the model's QR reader; no ML Kit, no Play Services). |
| `src/main/kotlin/com/deappje/android/calendar/` | `ProviderCalendar`: the phone's calendar provider behind the model's `PhoneCalendar` seam, for the mirror. |
| `src/main/kotlin/com/deappje/android/keystore/` | The Android Keystore parts: the AES key the secrets file is sealed under, the X25519 key inside the Keystore (API 33+), and `DeviceKeys`, which decides between them. |
| `src/main/kotlin/com/deappje/android/push/` | The push-token seam, `FirebasePush` and `PushService`. |
| `src/main/kotlin/com/deappje/android/location/` | `PlatformPositioning`, the platform's side of the model's `Positioning` seam, and `LocationService`, the foreground service that takes the fixes while a position is shared. |
| `src/preview/` | The preview APK (`//android:preview`): the app's screens over the core's in-memory server with a seeded group, for looking at them on a device (below). Test only; nothing of it is in the app. |
| `src/test/kotlin/com/deappje/android/` | One `kt_jvm_test` per seam, `EndToEndTest` over the in-memory server, and the feature suite (below). |

## The seams, as chosen

- **Secrets**: a file under the app's no-backup directory, each value sealed
  with AES-256-GCM under a key in the Android Keystore (alias
  `deappje.secrets`), the name as associated data. Not
  `EncryptedSharedPreferences`: `androidx.security:security-crypto` is
  deprecated as a whole, and this is sixty lines over `javax.crypto`.
- **DeviceKey**: on Android 13 and later an X25519 pair inside the Android
  Keystore (alias `deappje.device`), the Diffie-Hellman step run in the
  Keystore. Where the Keystore cannot (older Android, a KeyMint without
  Curve25519), an X25519 key in software whose secret lives in the Secrets
  store. A key, once minted, is kept for good: the server refuses a changed
  key under a known device id. The sign-in and device screens say which one
  is in use. The software ladder is RFC 7748 over `BigInteger`: tested
  against the RFC's vectors, not constant-time, and used only where the
  Keystore cannot be.
- **Storage**: one file per key under the no-backup files directory, the
  key's UTF-8 as a URL-safe base64 file name; writes land through a rename.
- **Random**: `SecureRandom`. **Clock**: `System.currentTimeMillis()`.
- **Transport**: OkHttp; the core sets every header, a status is an answer,
  only the network is an error, and that error is the offline state.

The model lives in the `AppGraph`, beside the core, not in an activity's
view model: a push reaches it whether an activity is there or not, a write
a tap started outlives a rotation, and its calls run off the main thread
(the core seals, opens and writes its store inside a call).

## Tests

Every test is a `kt_jvm_test` against the generated bindings with the host
build of the core on JNA's path (`HostCore.kt`), so a Kotlin call that no
longer matches the core's exported interface fails on a laptop or the Linux
runner, before any emulator.

The feature suite of `docs/01-deappje/03-testing.md` ("Feature suites") is
here scenario by scenario, each test named by its F number, over the core's
in-memory `ModelServer` with the seams in memory (`World.kt`) and nothing
mocked in the core:

| Target | Scenarios |
|---|---|
| `CoreFeatureSuite` | F01-F05 session and device, F06-F12 groups, F13-F17 history and the window, F40-F43 conflicts |
| `ObjectsFeatureTest` | F20-F34 every object type (F35 is skipped by the document's own rule) |
| `ShellFeatureSuite` (`screens/`) | F50 the wake-up dispatcher; F60-F69 and F80-F88 the screens and media; F70-F79 and F89 what the core derives, on the screens (timeline, calendar and its mirror, balances, tallies, unread, retention, export, pairing, devices, groups that are gone); F18, F19, F36-F39, F44, F51-F55 the follow-ups (parts of the server down, offline start, files and expired files, note sessions, one section's objects, refused writes, subgroup trust, rotation, the general pool, a file attached offline); F99 live location, with the positioning in memory |

**How a screen is tested.** The screen scenarios drive the screen's state
holder, `AppModel`, and assert what it holds: Compose is not rendered in a
test. Rendering Compose on the JVM under Bazel was not attempted: it means
Robolectric with an Android runtime jar under rules_android's
`android_local_test`, or a second build of every screen against Compose for
desktop, and either is a dependency fight of its own beside the first pass.
So the split is strict instead: `model/` holds every decision (what a row
says, whether an action is offered, what a form refuses, what a tap does)
and is plain Kotlin the tests compile; `ui/` only draws it. What this does
not cover is the drawing itself: a composable that crashes or lays out
badly is found on a device, with the preview APK (below), not here. That
is how the keyboard covering the message field and a new post landing
above the screen were found. A screen that grows a decision of its own is
a screen the suite no longer covers.

Media's arithmetic and budget (`model/Media.kt`) run in the tests over a
fixed image with `javax.imageio` where the phone has `BitmapFactory`
(`screens/ImageIoCodec.kt`); the picker and the camera are the platform's
and are not driven. The invite's QR and a device's pairing QR are read back
by ZXing's decoder, through the function the scanner hands its frames to.
The phone's calendar, the kept files and the positioning are seams with a
memory stand-in; a fix is what the test hands over while the positioning is
on, as the service does on a phone.
A part of the server down, or no network at all, is the model server's own
to play (`setOutageOf`, `setOffline`); a phone reopened with nobody asked
is `World.reopened`, one straight from its first sign-in `World.fresh`.

## Looking at the screens

The tests do not draw. `//android:preview` is a second, test-only APK that
runs the app's real screens and model over the core's in-memory server on
the device, with three people's phones and a group that has something in
every section: no network, no sign-in, no account.

```sh
bazel build --//:apps //android:preview
"$ANDROID_HOME/platform-tools/adb" install -r bazel-bin/android/preview.apk
"$ANDROID_HOME/platform-tools/adb" shell am start -n com.deappje.android.preview/.PreviewActivity --es section Chat
```

`--es section <Timeline|Chat|Photos|Lists|Notes|Calendar|Polls|Money|Map>`
opens the group on that section, `--es page Members|Invite|Settings` a page
beside them, `--es open album|photo|list|note|pool` what a tap leads to,
`--es screen Approvals|ThisDevice|Groups` a screen outside the group,
`--es as viewer` everything as the group's viewer sees it, `--ez offline
true` takes the network away (`false` gives it back), and `--es show
refused` puts up the refused-writes dialog. It is the app from there on:
every tap and every form works, against the three phones in memory. A
screenshot is `adb exec-out screencap -p > shot.png`.

Bob shares his position for 8 hours from a made-up place, so Members says
so. The first phone shares from the emulator's own positioning, through
the app's service: `adb emu geo fix <lng> <lat>` moves it, and the
viewer's Members page (`--es as viewer --es page Members --ez offline
false`, which syncs) shows how long ago it was taken.

## Building

The SDK and NDK come from the environment; the laptops install them with
Homebrew (`android-commandlinetools`), platform `android-35`, build-tools
`35.0.0`, NDK `27.3.13750724`, and apps.yaml pins the same on the runner.

```sh
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
export ANDROID_NDK_HOME=$ANDROID_HOME/ndk/27.3.13750724

# The debug APK, the core built for arm64-v8a and x86_64 (the platforms in
# .bazelrc's `# --- android/ ---` block), talking to preview:
bazel build --//:apps //android:app
# ... or to live:
bazel build --//:apps --//:environment=live //android:app

# The tests: each seam, two phones over the in-memory server, the feature suite.
bazel test --//:apps //android/...
```

Without `--//:apps` nothing here is built, and without `ANDROID_HOME` in the
environment `bazel build //...` still passes: the server, the core's host
tests and the web client never touch the SDK.

After a change to the Maven artifacts in `MODULE.bazel`:

```sh
REPIN=1 bazel run --//:apps @maven_app//:pin
REPIN=1 bazel run --//:apps @maven_host//:pin
```

Bazel merges a library's components into the app's manifest but never its
`uses-permission` entries: a dependency that needs a permission needs it
named in `AndroidManifest.xml`.

## Push

There is no `google-services.json` and no Gradle plugin to read one. The
four values Firebase Cloud Messaging needs are build flags, empty by
default:

```sh
bazel build --//:apps //android:app \
  --//android:firebase_project_id=<project id> \
  --//android:firebase_application_id=<mobilesdk_app_id, "1:...:android:..."> \
  --//android:firebase_api_key=<current_key> \
  --//android:firebase_sender_id=<project_number>
```

With all four the app starts Firebase from them (`push/FirebasePush.kt`),
asks for the token and hands it to the core (`setPushToken("fcm", ...)`),
and `PushService` gives every data message to the dispatcher. With any of
them empty the source is `NoPush` and Firebase is never started: its init
provider is removed from the manifest and messaging's auto-init is off.
Wake-ups are then the foreground and the 30-second timer, which the core is
designed for (`core/AGENTS.md`, "Wake-ups"). A push shows no notification:
it is a hurry-up. The one notification the app shows is the location
service's, while a position is shared.

## Running on an emulator

```sh
# Once: the emulator, a system image for the machine (arm64-v8a on Apple silicon, x86_64 on Intel) and a device.
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" emulator "system-images;android-35;default;arm64-v8a"
"$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n deappje -k "system-images;android-35;default;arm64-v8a" -d pixel_6
# With a window, or without one (-no-window -gpu swiftshader_indirect) and screenshots over adb.
"$ANDROID_HOME/emulator/emulator" -avd deappje &

bazel build --//:apps //android:app
"$ANDROID_HOME/platform-tools/adb" install -r bazel-bin/android/app.apk
"$ANDROID_HOME/platform-tools/adb" shell am start -n com.deappje.android/.ui.MainActivity
```

The image and the emulator take about 3 GB. Sign in with Basable opens
Kratos's flow in a Custom Tab; the browser returns to
`deappje://auth?code=...`, which the activity's intent filter takes. On
the API 35 `default` image the Keystore gave no Curve25519 key, so the
device key there is the software one with its secret sealed under the
Keystore, and the sign-in and device screens say so.
