# The Android app

Kotlin and Jetpack Compose over the shared Rust core, bound through UniFFI
(`docs/01-deappje/05-deployment.md`, "The apps"; `core/AGENTS.md` for the
core and its seams; `docs/01-deappje/07-shells.md` for what every shell
shows). The shell renders what the core answers and does what only the
platform can: the browser for the sign-in, the Keystore for the keys, files
for the store, OkHttp for the network, the photo picker and the camera, the
share sheet, push. It never parses an object value, never holds a group key,
never calls the server itself, and never derives: a number the core does not
give yet is not on the screen.

## What the app does

The screens of the screen map (`07-shells.md`), by the same names:

| Screen | What is there |
|---|---|
| Sign in | The one button; the sign-in runs in a Custom Tab and returns to `deappje://auth`. |
| Groups | The groups, subgroups under their parent; create; join by a pasted link, or by a link the phone was asked to open; a group without keys in its waiting state; the sync indicator. |
| Group | The title, and under it the sections as a scrolling bar in the fixed order; Members, Invite and Group settings from "More". |
| Timeline | Posts newest first with their photos, reactions and comments; compose text and photos; edit and delete on one's own. |
| Chat | Messages oldest first; a reply in its thread with the start of what it answers; photos; edit and delete on one's own. A subgroup that is a side chat is listed here, and is a chat alone when opened. |
| Photos | Albums with their covers; an album's photos; a photo full size with caption, comments and reactions; make it the cover. A photo opens the same way from a post or a message. |
| Lists | Todo lists; items in `pos` order with tick, assignee and due date; move up and down. |
| Notes | Notes by title; the editor, whose text goes to the core before every sync. |
| Calendar | Events under the day they start on; create and edit in a form that refuses an end before its start. |
| Polls | A choice poll and a dates poll; one's own answer, and changing it. |
| Money | The pools, the general pool first; a pool's expenses in the three splits and its settlements (deleted, never edited); a ticket expense's shares, each with its file, handed over to another member. |
| Places | Venues by category with comments and reactions. A list and no map, by decision (`07-shells.md`). |
| Members | Members with roles; an admin changes a role and removes a member, after which the keys are rotated; one's own profile; leave. |
| Invite | Role, expiry, uses; the link, its QR, the share sheet or the clipboard. |
| Approvals | Pending key requests with the device's code and whether the invite vouches for it; approve. |
| Group settings | Name, description, picture, message retention, a subgroup's kind; the upload quality for this group on this phone; a new subgroup. |
| This device | The device's code, where its key lives, the default upload quality, sign out. |

**Media** is not a screen: wherever a photo is attached the system photo
picker or the camera hands over the file, the shell resizes it to the
upload quality and makes the thumbnail (at most 64 KiB, 320 pixels on its
longer edge), and the core encrypts and uploads. The upload qualities are
the shell's own choice, since no document names them: Small (1024 px),
Standard (1600 px, the default), High (2560 px), each a re-encode that also
drops the camera's metadata, and Original (the file as picked, metadata and
all). The phone has a default and a group can have its own on this phone.

**Push**: a Firebase data message reaches `PushService`, which hands its
string map to the wake-up dispatcher (`core/AGENTS.md`, "Wake-ups"). The
token source is Firebase's when the build was given a Firebase project,
`NoPush` otherwise; see "Push" below.

## What it does not do yet

The second pass (`07-shells.md`, "Order", F89), which waits for the core's
derivations: none of it is computed in the shell meanwhile.

- **Derived views**: the timeline's activity from the other sections, member
  birthdays and a yearly event's later years in the calendar, poll tallies,
  balances and "settle up", unread counts.
- **The device's QR and pairing by scan**: what a pairing QR says is the
  core's. The device page shows the code as text and draws the QR when the
  core answers its content; Approvals has no scanner yet.
- **Export**, of a group and of everything.
- **The calendar mirror** into this phone's calendar.
- **The map** of Places: it comes with tiles the project serves itself.

Smaller things the first pass left, each the shell's own:

- A ticket's file is fetched when it is opened; the holder's own tickets are
  not yet kept on the phone for a gate without network, and a photo's
  full-size file is fetched each time it is opened (nothing is cached, and
  there is no local quality setting for downloads).
- A photo's `taken_at` is not read from the file.
- The note editor hands its text to the core before every sync, so another
  device's writing is merged, never overwritten; what is typed in the
  moment a sync that brings such writing is under way is replaced by the
  merged text. Closing that window needs an editing session in the core
  (`saveNote` takes the whole text against the note as stored).
- An event's and a venue's position is kept when it is there and cannot be
  set: there is no map to set it on.
- Started without network, the app waits and says it is offline: the core
  asks the server who the kept session signs in as and which groups there
  are, so nothing the phone holds can be shown until it answers.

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

## What is where

| Path | What |
|---|---|
| `BUILD.bazel` | The bindings (compiled for the phone and for the host tests), the seams, the model, the app, the APK, the tests. Every target is behind `--//:apps`. |
| `ndk.bzl` | A module extension around rules_android_ndk's repository: the NDK when `ANDROID_NDK_HOME` is set, an empty repository otherwise, so the server's `bazel test //...` never needs one. |
| `environment.bzl` | `Environment.kt`, generated from the root `environments.bzl` by `--//:environment` (`preview` by default, `live` from apps.yaml on main), and the host of an invite link for the manifest. The base URL is never typed in Kotlin. |
| `firebase.bzl` | `FirebaseConfig.kt`, generated from the four `--//android:firebase_*` flags. |
| `maven_app_install.json`, `maven_host_install.json` | The pinned Maven graphs of the app and of the host tests (`MODULE.bazel`, the `# --- android/ ---` block). |
| `src/main/kotlin/com/deappje/android/shell/` | The six seams in plain Kotlin, no Android API: `SecureRandomSource`, `SystemClock`, `FileStorage`, `EncryptedFileSecrets`, `SoftwareDeviceKey` with `X25519`, `OkHttpTransport`; and `FilePreferences`, the shell's own settings file. The same sources are compiled for the host tests. |
| `src/main/kotlin/com/deappje/android/model/` | `AppModel`: the screens' state and every call into the core, in plain Kotlin with no Android and no Compose in it. One file per section holds its rows, how they are read from the core's objects, and its writes. `WakeUps` is the push dispatcher, `Media` the resize arithmetic and the thumbnail's budget. The same sources are compiled for the host tests. |
| `src/main/kotlin/com/deappje/android/ui/` | `MainActivity` (the Custom Tab, the `deappje://auth` return, an opened invite link, the foreground sync loop) and the Compose screens, which draw the model's state and turn a tap into one of its calls. |
| `src/main/kotlin/com/deappje/android/media/` | The platform's side of media: `BitmapCodec` (decode, orient, scale, JPEG), the photo picker and the camera, the document picker, handing a file to a viewer. |
| `src/main/kotlin/com/deappje/android/keystore/` | The Android Keystore parts: the AES key the secrets file is sealed under, the X25519 key inside the Keystore (API 33+), and `DeviceKeys`, which decides between them. |
| `src/main/kotlin/com/deappje/android/push/` | The push-token seam, `FirebasePush` and `PushService`. |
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
| `ShellFeatureSuite` (`screens/`) | F50 the wake-up dispatcher, F60-F69 and F80-F88 the screens and media |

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
badly is found on a phone, not here. A screen that grows a decision of its
own is a screen the suite no longer covers.

Media's arithmetic and budget (`model/Media.kt`) run in the tests over a
fixed image with `javax.imageio` where the phone has `BitmapFactory`
(`screens/ImageIoCodec.kt`); the picker and the camera are the platform's
and are not driven. The invite's QR is read back by ZXing's decoder.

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
designed for (`core/AGENTS.md`, "Wake-ups"). No notification is ever shown:
a push is a hurry-up, and the app asks for no notification permission.

## Running on an emulator

```sh
# Once: a system image for the machine (arm64-v8a on Apple silicon, x86_64 on Intel) and a device.
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "system-images;android-35;google_apis;arm64-v8a" emulator
"$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n deappje -k "system-images;android-35;google_apis;arm64-v8a"
"$ANDROID_HOME/emulator/emulator" -avd deappje &

bazel build --//:apps //android:app
"$ANDROID_HOME/platform-tools/adb" install -r bazel-bin/android/app.apk
"$ANDROID_HOME/platform-tools/adb" shell am start -n com.deappje.android/.ui.MainActivity
```

Sign in with Basable opens Kratos's flow in a Custom Tab; the browser
returns to `deappje://auth?code=...`, which the activity's intent filter
takes. The emulator's Keystore has Curve25519, so the device key is the
Keystore one there.
