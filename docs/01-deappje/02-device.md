# `device`

Owns devices, their public keys and push tokens, the wrapped group keys, and key requests. Plain
executor. The server stores key material it cannot open: a wrapped key is ciphertext produced on
one member's device for another device's public key. Directive §2 per table, §6 for the two push
calls, §7 per message.

## Tables

### `device`

| column | type | notes |
|---|---|---|
| id | uuid | primary key, client-minted on first registration |
| user_id | uuid | Kratos identity id |
| public_key | bytes | X25519, for wrapping |
| platform | string | `ios`, `android`, `web` |
| push_provider | string, nullable | `apns`, `fcm` |
| push_token | string, nullable | |
| created_at | timestamp | |
| last_seen_at | timestamp | |

Index `(user_id)`. A device is registered by the logged-in user and only they can change it.

### `wrapped_key`

| column | type | notes |
|---|---|---|
| id | uuid | primary key |
| group_id | uuid | |
| key_id | int32 | the group's key generation; an object names it in the plaintext header of its value |
| device_id | uuid | the device this copy is wrapped for |
| wrapped | bytes | ciphertext |
| wrapped_by_device | uuid | provenance |
| created_at | timestamp | |

Unique `(group_id, key_id, device_id)`. Index `(device_id)`.

Invariants: a row is accepted only if the target device's user is a member of `group_id` and the
wrapping device's user is a member (`CheckMembershipRequest`, twice). On `MemberRemoved`, every
row for that user's devices in that group is deleted. The server never validates the ciphertext;
a bad wrap is detected on the receiving device and re-requested.

### `key_request`

| column | type | notes |
|---|---|---|
| id | uuid | primary key |
| group_id | uuid | |
| device_id | uuid | the device asking |
| invite_id | uuid, nullable | set when the request follows an invite |
| invite_tag | bytes, nullable | `HMAC-SHA256(invite_secret, device_public_key)`; opaque to the server |
| created_at | timestamp | |

Unique `(group_id, device_id)`: a row is an open request, a repeat from the same device returns
it, and fulfilment deletes it. A request is created by a device whose user is a
member but which holds no key; every device that holds a key for the group is pushed. Fulfilment
is a human act: the holder's client shows the requesting user, platform and the fingerprint of
the requesting device's public key (the requester reads it off their own screen), and a person
has the keys wrapped and `FulfilKeyRequestRequest` called.

Since 2027-01-01 an approval does two things, and needs something for each. It verifies the
requesting device's public key to the holder, and it hands over keys the requesting device can
take for real: every wrap is sealed under a secret the two devices shared before it was made
and the server never had ("Key exchange protocol" below), so the device that asked opens its
first key only from someone who holds that secret. The ways a person approves, in order of how
often they happen:

1. **Through an invite** (remote, the normal join and the rejoin after a lost phone; also a
   member's further device, which opens a link of a group they are in already: the server
   changes nothing and the request carries the tag). The invite link carries a secret in its
   URL fragment that the server never sees. The joiner's device attaches `invite_tag =
   HMAC-SHA256(secret, its public key)` to the request and keeps the secret until its keys are
   there. The device that created the invite (or any device that holds the secret, which is an
   encrypted `invite_secret` object of the group) recomputes the tag; a match proves the
   request came through that link and that the key is the one the joining device holds. A tap
   approves it, and the wraps are sealed under the invite's secret. A server cannot forge the
   tag, and a wrap it makes is opened by nobody.
2. **By the pairing code** (same room: a user's own new device, a friend sitting next to
   them). The requesting device shows a QR whose text is `deappje://pair/<device id>/<SHA-256
   of its public key, 64 hex>/<its pairing secret, 64 hex>` (the core's `pairingCode`); the
   holder scans it, or takes it as pasted text, and the core approves that device's pending
   requests whose public key hashes to it (`approvePairing`), refusing a mismatch, and seals
   the wraps under the secret the code carries. The whole hash, not the short fingerprint, so
   a swapped key is caught on 256 bits; the fingerprint a person reads is the start of the
   same hash. The secret is 32 bytes of the device's own, kept for as long as it is registered.
   The code is therefore to be read off the device's screen, or passed along where nobody else
   reads it: whoever has read it and controls the server could hand that device a first key
   of their own making. It gives nobody a key of a group.
3. **A subgroup's request, by a tap**, from a device in the parent group: the wraps are sealed
   under the parent's key (below, "Subgroup trust is parent trust"), and the person compares
   the code as before.

**Comparing the code by eye and tapping no longer hands over keys where nothing else is
shared** (a top-level group, no invite this device can check). The comparison proves the asking
device to the holder and nothing to the asking device, which would have to take its first key
from whichever device the server says approved it: a server that answered the request itself
would be believed. The core refuses that tap (`ApprovalError::NeedsPairing`,
`PendingRequestView.needs_pairing`), and the device is approved by its pairing code, or by
opening an invite link. The fingerprint still stands on both screens: it says which device
asks.

**What is approved is what the screen showed.** The list of requests is the server's answer,
and so is the request when the tap comes. The shell hands `approveKeyRequest` back the device,
the fingerprint and the invite's verdict it displayed, the core reads the request again and
wraps only when it still names that device with that key and the invite still vouches as
shown; otherwise `ApprovalError::Changed` and nothing is wrapped. Before 2027-01-01 the tap
carried the request's id alone, and a server that put its own device under that id between
the list and the tap was handed every generation of the group's key.

There is no silent path, not even for the same user's devices, and since 2027-01-01 not for a
subgroup's request either: a server could insert a device row under the victim's own user id
and the victim's phone would wrap for it. The server cannot tell a verified tap from
automation; what it enforces is the trust rule below, and what the clients enforce is that
nothing is wrapped without a person, and nothing that a device the server made up could open.

The browser is one of these devices: it pairs by showing the QR after Sign in with Basable
(round 17; the pairing scan is the only one). Without "remember this browser" its device key and
local store live in memory for the session and the device row is deleted on logout. With it both
stay in the browser's profile across sign-outs, until the person unticks it, signs out with
"forget this browser" or deletes the account: the browser then deletes its own device row and
erases both (2027-01-01; `frontend/react/README.md`, "Remember this browser"). A phone signs
in through the same Kratos, by its native OIDC flow in the system browser (`01-architecture.md`);
the session token it gets back is what `RegisterDeviceRequest` and every later call carry.

## Trust rule

The server never seeds trust. A device holds a group's keys only through fulfilment by a device
that already holds them; a rotation wraps the new key only for devices that hold the previous
one (`ListDevicesRequest` for a group lists key holders whose user is a member, nothing
else). The first device in a group is the creator's, which mints key 1 and wraps it for itself.

Until 2027-01-01 that rested on the server's own answers: `ListDevicesRequest` names the
devices a rotation wraps for, `GetWrappedKeysRequest` hands over the wraps and the public key
of whoever made them, and a device pinned an unknown key the first time it saw one. A server
that listed a device of its own among a group's holders was wrapped the next generation, and
one that sealed a key of its own for every holder, from a device it made up, had that key
taken as the group's next (the security review of 2026-12-31). Now the rule is held by the
wrap itself: it is sealed under a secret the wrapping and the receiving device both held
before, so a device the server names opens nothing, and a wrap the server makes is opened by
nobody. What the server says still decides who is *asked* (which devices a rotation wraps
for, which requests a holder is shown); it no longer decides who can *read*.

**Subgroup trust is parent trust.** A device that holds the parent's key was verified by a
person when it joined the parent, so a subgroup's keys go out sealed under the parent's key:
only a device that holds it opens them. The device that adds a member (`AddMemberRequest`,
`02-group.md`) lists that user's holder devices on the parent (`ListDevicesRequest`) and
publishes the subgroup's key wrapped for each of them at once; a device the server lists
there that holds no key of the parent has a wrap it cannot open. A subgroup key request is
approved by a person with a tap, and its wraps are sealed the same way. The parent is the one
the device first heard the subgroup to have (the one it asked for, on the device that made
it): a group whose key a device holds takes no parent on the server's later word, and no
group is its own.

Until 2027-01-01 a holder's client also answered a subgroup's request **without a person**,
at every sync, when the server listed the asking device among the parent's holders. The
parent, the request and that list were all the server's answers, so a server could name any
group a device held as the "parent" of another, make up a request from a device of its own,
list that device as a holder, and be handed every generation of the key. That path is gone.
It can come back once the parent and the parent's device set are read from data sealed under
the parent's key; until then the convenience lost is this: a member's further device that
joins the parent later, and a member added to a subgroup by someone whose device did not mint
its key (or after the subgroup's first rotation), wait for a holder's person to tap, where
before the next holder's sync answered them.

## Key exchange protocol (client core; the server relays bytes)

| Key | Where | Algorithm |
|---|---|---|
| device key | one X25519 keypair per device, generated on the device, private half in the Secure Enclave-backed keychain / Android Keystore / a non-extractable WebCrypto key; the public half is `device.public_key` | X25519 |
| group key | 32 random bytes per `(group_id, key_id)`, minted on a member's device | XChaCha20-Poly1305 for object values, random 24-byte nonce, associated data = `group_id`, `id` and the value's plaintext header (`type`, `schema_version`, `key_id`) so nobody can re-label a ciphertext |
| blob key | 32 random bytes per file, stored with the file's slot, hash and size inside the owning object's value | XChaCha20-Poly1305 over the file; unchanged by rotation, so a holder re-uploads the same bytes to the same key |

A wrap (`wrapped_key.wrapped`) is HPKE (RFC 9180) with DHKEM(X25519, HKDF-SHA256), HKDF-SHA256
and ChaCha20-Poly1305, sender = the wrapping device's static key, recipient = the target
device's public key. A new holder receives one wrap per `key_id`, so a new member gets the
full history.

**The second wrap format (2027-01-01): a wrap is bound.** It is sealed in HPKE's **AuthPSK
mode**: the sender's static key as before, and a pre-shared key both devices derive from a
secret they held before the wrap was made. Without that secret nobody opens the wrap and
nobody makes one that opens, whatever device keys they hold. Which secret is the wrap's
**binding**, said in its first bytes:

```text
wrapped   = 0x02 ‖ kind ‖ what the kind names ‖ enc (32) ‖ ciphertext
  kind 0  own      (nothing)                              Auth mode, no pre-shared key
  kind 1  chain    base key id (4, big-endian)            an earlier generation of this group
  kind 2  invite   invite id (16)                         the secret of that invite link
  kind 3  pairing  (nothing)                              the receiving device's pairing secret
  kind 4  parent   parent group id (16) ‖ key id (4)      that generation of the parent's key
plaintext = group key (32) ‖ roster (16 per user)
info      = "deappje wrap 2" ‖ group_id ‖ key_id ‖ device_id ‖ wrapped_by_device
aad       = psk_id = every byte before enc
psk       = HKDF-SHA256(ikm = the secret, info = label ‖ what the kind names ‖ group_id ‖ device_id)
            labels: "deappje wrap 2 chain", "… invite", "… pairing", "… parent"
```

| Binding | Made by | Opened by a device that |
|---|---|---|
| `chain` | a rotation, for every holder the server lists, bound to the newest generation the rotating device holds | holds that base generation. A device that never held a key of the group neither makes nor opens the next one. |
| `invite` | a tap on a request whose invite tag verifies | joined through that link and still keeps its secret (until the group's first keys are there) |
| `pairing` | `approvePairing`, with the secret in the scanned code | showed that code |
| `parent` | `addMember` on a subgroup, and a tap on a subgroup's request | holds that generation of the key of the parent it knows the subgroup to have |
| `own` | a device for itself (generation 1 of a group it makes) | is that device: its own key is the proof, and it uses the key it holds, never the one the server hands back |

The head is the AEAD's associated data and the pre-shared key's id, so a wrap cannot be given
another head, and the pre-shared key is derived for one group and one receiving device, so a
secret makes a different key wherever it is used. The **roster** is what the wrapping device
says about the key: the users who have held it as far as it knows (the members it minted it
for; for a hand-over, who its own record names). It is what lets a receiving device see that
someone who had the key is gone ("Key rotation"). A wrap bound to a key that arrives in the
same answer (the generation before it, the parent's) is opened once that key is in, whatever
order the server lists them in; one bound to nothing the device holds is not opened and is
tried again at the next sync.

Why this and not a signature or a roster in the log: both ends already hold exactly the
secret that defines who may read (the previous generation, the invite's secret, the parent's
key), the primitives are the ones in the tree (the core's own HPKE, checked against the
`hpke` crate in both modes; `hkdf`), and nothing changes on the wire: `wrapped` is bytes to
the server. The invite's secret is 16 bytes, less than the 32 RFC 9180 asks of a pre-shared
key; it is an HKDF input here and 128 bits of it are out of reach all the same.

**The first format** (80 bytes: `enc ‖ ciphertext`, HPKE Auth mode, `info` = `group_id ‖
key_id ‖ device_id ‖ wrapped_by_device`, nothing shared) is what every wrap was before
2027-01-01. It proves which device key sealed it and nothing about that device, which is the
hole. It is told apart by its length and still opened in two cases, neither of which a server
can stage: a wrap a device made for itself, and a wrap from a device whose key this device
had **pinned before it first ran a core that binds its wraps** (the set is written once, at
that first open, under `v`, and never grows). So a group made before the change opens as it
did, and a generation published before the change still reaches a device that had not fetched
it. No device makes a wrap in the first format any more, so a device running an older core
cannot open what a newer one wraps: every device updates.

Trust in the client core: the fingerprint shown at approval is SHA-256 of the device public key
as a short code; a device **pins** the public key of every device it has wrapped for, and of
every device a wrap from which it has opened, and a different key under a known device id is
refused and surfaced (a changed safety number). A device whose wrap did not open is not
pinned: it proved nothing. Kratos sessions authorise API calls and carry no key material.
Crates: the core's own HPKE over `x25519-dalek`, `hkdf` and `chacha20poly1305` (the `hpke`
crate is its test oracle), all wasm-capable.

**What the bound wrap does not close.** The secret proves that the other end held an earlier
key, the link or the parent's key; it does not prove that it is still a member. A server that
works together with someone who did hold such a secret (a removed member, whose device it
keeps listing among the holders; a member of a parent group, whose device it lists as
another member's) can still have a later generation wrapped for that person, or a key of
that person's making taken. Who is a member, and whose a device is, remain the server's word
until a roster of devices is sealed in the group itself.

## Key rotation

On `MemberRemoved`, after deleting the removed user's wrapped keys, `device` pushes a
`rotate` wake-up to every remaining key-holder device. On `RemoveDeviceRequest` it does the
same for each group the removed device held a key for (2027-01-01): that device still has
every key it held, and the one a person removes is often the one they lost. The payload is the
same (`reason: rotate`, the group), so a client needs nothing new to hear it; whether it
rotates on it is the core's rule, which so far rotates when a member is gone. One of them mints key `n+1`, wraps it for
every device listed by `ListDevicesRequest` (holders of key `n`), and calls `PublishWrappedKeysRequest` with the whole
batch. Two devices racing produce two batches with the same `key_id`; the unique index makes the
second insert a no-op per row, and since both batches wrap *different* keys under the same id,
the handler refuses a batch whose `key_id` already has rows from a different `wrapped_by_device`.
The loser re-reads and adopts. Old objects stay under old key ids; the keyring on every device
holds all of them.

The refusal holds while the device that published the generation stands: it is registered and
its user is a member of the group. A generation whose publisher is gone, or whose user is no
longer a member, **gives way** (2027-01-01): the next device to publish that key id is
accepted, and every row of the old generation is deleted in the same transaction, whoever
wrapped the copy. Without this a member who expected to be removed could publish the next key
id with one wrap for someone else's device: the removal deleted only the rows wrapped *for* the
removed user's devices, that row stayed, it named a publisher nobody could adopt from, and
every rotation after it was refused, so the group went on encrypting under the key the removed
member holds.

Giving way is bounded twice, because a publisher that no longer stands is also the ordinary
state of a generation the group lives on: the phone that published it was replaced, or the
member who rotated has left since.

- **It takes no holder's copy.** The new batch must land a wrap for every device that holds the
  old generation, is registered and whose user is a member; a batch that leaves one of them out
  is refused like any second publisher (`adopt it`). An honest rotation wraps for every holder
  `ListDevices` names, which covers them. Without this bound a member could give a second
  device of their own every key but the latest and publish the latest again for that device
  alone: every other device would lose its row, and with it its standing as a holder of that
  generation, so nobody could rotate past it or hand it to a joiner.
- **Never key 1.** The first generation has none before it to say who may publish (a rotation
  is published by a holder of the previous key; a first key by any member's device), so it
  stays its publisher's whether that device stands or not. It cannot be squatted either: a
  group's id is the server's, and its creator is its only member when key 1 is published.

What goes is the server's rows. A device that had taken the old generation into its keyring
still holds that key locally and skips the new wrap under the same id, which is the core's to
mend (it re-reads its wraps and takes the copy whose wrapper changed, or rotates once more).

The client side, as it stands since 2027-01-01 (`core/src/facade/rotation.rs`):

- **Who rotates.** A wake-up is a hurry-up and a browser gets none, so a device finds out by
  itself at every sync. It keeps, for the generation it holds as the latest, the users who
  have held it and the devices that have (`w/<group>`): the members it minted it for, or the
  roster and the wrapping device of the wrap it received, and every member and holder device
  it has seen since. When one of those users is no longer a member, or one of those devices
  no longer among the holders, it mints the next generation. So the rotation follows a member
  leaving or being removed, **a device taken off its owner's account** (it still has every
  key it held, and may be the one that was lost), and a generation **minted by someone who
  then left**, or minted while someone was still here who has left since: the wrap says who
  it was for, so whichever holder syncs next rotates, not only the device that minted it.
  Before, a device that received a generation it had kept no company with started its record
  from who was there at that moment, and a generation published by a member just before their
  removal was kept for good.
- **A rotation that cannot be published is not done.** When the next key id is another
  device's and its wrap cannot be opened here (a member published something that is no key,
  or left this device out), the rotation tries the id after it, bound to the last generation
  this device holds, which every holder of that one opens. When that is refused too, the sync
  says so (`SyncReport.failures`, `rotateKeys` fails), records nothing, and tries again at
  the next sync. Before, a refused rotation was taken for a finished one and never tried
  again, and the group went on under a key the removed member held.
- **A generation that gave way.** The server lets a generation whose publisher is gone give
  way to another device's under the same id, when the new batch leaves no holder out
  (`PublishWrappedKeysRequest`). A device that holds a key under that id sees a wrap from
  another device than its key came from, opens it like any wrap, and when it holds another
  key takes that one: what it seals from then on is under the key everyone holds. The key it
  held before is kept for reading what was sealed under it (`k/<group>/<key id>/<n>`).

## Messages

| Handles | Response | Behaviour |
|---|---|---|
| RegisterDeviceRequest | Device | upsert for the caller |
| SetPushTokenRequest | Device | |
| ListDevicesRequest | DeviceList | the devices holding a key for a group whose user is a member, with public keys; the caller must be a member of the group now and the calling device a holder |
| RequestGroupKeysRequest | KeyRequest | caller's user must be a member; insert the row with optional `invite_id` and `invite_tag`, relayed opaque; push every holder device |
| ListKeyRequestsRequest | KeyRequestList | open requests in the groups the calling device holds a key for and its user is a member of now, with the requesting device's platform and public key |
| FulfilKeyRequestRequest | KeyRequest | caller must hold a key for the group, be a member of it, and be `admin` or `member` unless the requesting device is the caller's own; every key id handed over is one the fulfilling device holds a copy of (2027-01-01: a row under a key id nobody published would make the fulfiller its publisher); insert the wrapped keys for the requesting device and delete the row in one transaction, push it; the requester sees its keys arrive, which is the fulfilment |
| PublishWrappedKeysRequest | WrappedKeyList | batch insert, rotation rule above; a generation whose publisher no longer stands gives way |
| GetWrappedKeysRequest | WrappedKeyList | every wrapped key for the calling device, optionally one group |
| GroupHeadAdvanced | (void) | silent push to every member device except the writer's |
| MemberRemoved | (void) | delete the wrapped keys and key requests of the user's devices; send `DeviceLeftGroup` per device of the user; push `rotate` to remaining devices |
| HistoryRequested | (void) | from `relay`: push `history` wake-up (request id, range) to the listed devices, which `relay` chose as the group's holders (every device whose ack is at or above the eviction floor), the requester excluded |
| HistoryReady | (void) | from `relay`: push `history_ready` wake-up (request id, `through_seq`, `complete`) to the requester device, which hands it to the core and syncs; a dropped one costs nothing, the core reads its request on every sync |
| RemoveDeviceRequest | Device | the owner removes one of their devices: delete its `wrapped_key` and `key_request` rows and the device; send `DeviceLeftGroup` per group it held a key for, and push `rotate` to the remaining holder devices of each |
| PurgeGroupKeysRequest | PurgeResult | from `group`'s purge pass: delete every `wrapped_key` and `key_request` row of the group; answer `remaining`. Idempotent. |
| PurgeUserDevicesRequest | PurgeResult | from `group`'s account purge: delete every `device`, `wrapped_key` and `key_request` row of the user's devices; answer `remaining`. Idempotent. |
| CheckDeviceOwnerRequest | DeviceOwnerCheck | from `relay` (2027-01-01): `{ device_id, user_id }` → `{ owned }`, true when the device is registered and that user registered it; a device id nobody registered, a removed one included, is nobody's. The rule every request of this nanoservice applies to its calling device, answered for the nanoservice that keeps a row per device and group |

| Sends | Response | To |
|---|---|---|
| CheckMembershipRequest | MembershipCheck | group |
| DeviceLeftGroup | (void) | relay: `{ group_id, device_id }` whenever a device loses its keys for a group (`MemberRemoved`, `RemoveDeviceRequest`, `PurgeUserDevicesRequest`), so `relay` stops waiting for its ack |

Push fan-out needs the member list; `device` asks `group` (`ListMembersRequest` is an api
message, so `device` uses `CheckMembershipRequest` per candidate device it already knows from
`wrapped_key` rows for the group: a device that holds a key is a device to wake). This avoids a
second membership read path and keeps `group`'s table private.

## External calls

| System | Call | Strategy | Irreversible | Argument |
|---|---|---|---|---|
| apns | send_apns | idempotent | no | The payload is a content-less wake-up naming a group or a reason; a duplicate costs one extra wake. Nothing a user sees. |
| fcm | send_fcm | idempotent | no | Same. |

Dispatched `Unfenced` from the request-path handlers (there is no claim), through `Call::dispatch`,
with `classify_transport`. Delivery failures are logged and dropped; the client polls heads on
foreground anyway. Both adapters get an `effecttest` audit against a simulator that records
sends.

Token invalidation (APNs 410, FCM `UNREGISTERED`) clears `push_token` through the repository.

## API

`DeviceService`: RegisterDevice, SetPushToken, ListDevices, RequestGroupKeys, ListKeyRequests,
FulfilKeyRequest, PublishWrappedKeys, GetWrappedKeys, RemoveDevice.

## Implementation record

What the code settled beyond the text above (`nanoservices/device`, 2026-10-30):

- **A device's public key never changes.** A registration under a known id with another key is
  refused (`FailedPrecondition`): the pinned keys on every peer would reject it anyway, and a
  device with a new key is a new device. A repeat refreshes the platform and `last_seen_at`.
- **Every request names the calling device**, which must be the caller's; the device, not the
  session, is what holds keys. `ListDevices` and `ListKeyRequests` are answered for a device
  that holds a key for the group; a non-holder lists nothing. (Since 2027-01-01 its user must
  also be a member now, below.)
- **Publishing a key**: for `key_id > 1` the publishing device must hold `key_id - 1`, and a wrap
  lands only for a registered device whose user is a member and, for a rotation, that holds the
  previous key; the rest of the batch is dropped and the answer shows what landed, so a client
  that listed holders a moment ago never fails for a member removed meanwhile. One publisher per
  key id, as designed. Any member may publish (a viewer included; the clients decide who
  rotates).
- **Fulfilment** deletes the request for a requester that is gone or no longer a member, and
  wakes the requester with reason `keys`. A viewer may fulfil for its own devices.
- **Wake-ups** carry `reason` plus ids as a string map (`push.rs`, the constants the plan asked
  for); the APNs payload is `{"aps":{"content-available":1},"wake":{...}}` as a background push,
  the FCM one a high-priority data message. The effect key is the event plus the device.
  Group-wide wake-ups ask `group` for the membership of each distinct holder user first.
- **The push secrets are optional** `secretKeyRef`s (the plan left the choice to the
  implementing session): requiring all five from day one would stop every preview deploy until
  an Apple push key and a Firebase project exist, while three nanoservices are still being
  implemented. Until they are added the app logs and drops every wake-up. Where to get them:
  Apple Developer, Certificates, Identifiers & Profiles, Keys, a key with the Apple Push
  Notifications service (the `.p8` file's text, its key id, the team id, and the app's bundle
  id); Firebase console, Project settings, Service accounts, Generate new private key (the
  JSON). `APNS_HOST=https://api.sandbox.push.apple.com` for a development build.
- **JWTs** (APNs ES256, Google RS256) are signed with `ring` and base64url, no JWT crate;
  tokens are cached fifty minutes behind a `std::sync::Mutex`.
- **`DeviceLeftGroup`** goes to `relay` for every device of a removed user, keys or not: relay
  may hold a row for a device that acked before its keys came.
- The unique indexes on `wrapped_key (group_id, key_id, device_id)` and `key_request (group_id,
  device_id)` the text declares were missing from the manifest and are now in both (migrations
  edited in place; a preview database that applied the plain ones is recreated).
- **A wrapped key is answered with the wrapping device's public key** (`wrapped_by_public_key`,
  joined from `device`, empty when that device is gone). Opening a wrap in HPKE Auth mode needs
  the sender's public key, and the recipient of its first key holds nothing yet, so it cannot
  list the holders to learn it; the pin rule above still applies to what it is handed (the
  client core, 2026-10-30).

What the security review of 2027-01-01 changed:

- **A key generation whose publisher no longer stands gives way** ("Key rotation";
  `handlers::publisher_allowed` answers `Keep`, `Replace` or the refusal, and never `Replace`
  for key 1; `publisher_stands` asks `group` about the recorded publisher's user;
  `replaces_whole` is the bound that no standing holder is left out; and
  `delete_generation_published_by` is one statement that drops the generation only if its
  publisher is still the one that was checked, so a generation another device published in
  between is never the one that goes. It answers whose copies went, and a copy that landed for
  a device the check had not seen rolls the publish back as `unavailable`).
- **Key rows are no membership.** `ListDevices`, `ListKeyRequests` and a fulfilment for one's
  own device were answered on the calling device's `wrapped_key` rows alone. Those rows go with
  `MemberRemoved`, which `group` sends after its commit and nobody retries, so a removal whose
  event was lost left the removed member's devices listing every holder's device (id, user,
  public key) and every joiner's request, for good. All three ask `group` now: `ListDevices`
  refuses a caller who is not a member and lists only holders whose user is one
  (`member_holders`, as the wake-ups always did), `ListKeyRequests` leaves out the groups the
  caller is not in, and `approver_allowed` refuses a non-member whoever's the device is.
- **Removing a device asks for a rotation.** `RemoveDevice` deleted the rows and told `relay`,
  and sent no wake-up: only the device that did the removing knew to rotate, and the others
  went on under keys the removed device holds. It now pushes `rotate` to the remaining holders
  whose user is a member, per group the device held (`Wakeup::Rotate { group_id, gone }`, where
  `gone` is the device and, after `MemberRemoved`, the user; it names the event in the effect
  key and is not sent). With the relay's device check (`02-relay.md`, "Whose a device is") a
  removed device also gets no row back: an ack of 0 asks this nanoservice, which no longer
  knows it. **Not done: ending the removed device's Kratos session.** The session is the
  user's, not the device's; nothing here records which session a device registered under, and
  `device` has no Kratos adapter (`group` has the one, for `delete_identity`). Revoking it
  means a session id on the `device` row taken from the validated session at `RegisterDevice`,
  and a `revoke_session` adapter on the admin API with its simulator and audit. Until then a
  removed device whose session is still valid (24 hours at most) can register again under a
  new id, and is a member's device like any other: it pulls ciphertext the rotation has put
  out of its reach, and can write as its owner.
- **A fulfilment hands over only keys the fulfilling device holds**
  (`handlers::hands_over_held_keys`, `permission_denied` for the whole batch otherwise). The
  core hands over its keyring, every key of which it holds a row for, so nothing honest changes.

## Implementation record, 2027-01-01: the client core after the security review

The review of 2026-12-31 (read, not run) found the key exchange resting on the server's
answers in four places. What the core does now, and what is still open:

- **Fixed: a subgroup's request answered without a person** on the server's word that its
  device held the parent's key. Removed; see "Subgroup trust is parent trust".
- **Fixed: an approval of whatever the server returned at the tap.** The tap is of what the
  screen showed; see the `key_request` section.
- **Fixed: generations accepted from, and wrapped for, any device the server names.** Wraps
  are bound; see "Key exchange protocol". A device that held nothing is approved through an
  invite, its pairing code or the parent's key, never by a comparison of codes alone.
- **Fixed: the rotation skipped or blocked when the removed member published the latest
  generation.** See "Key rotation".
- **With the server's changes of the same day**: a viewer's device neither claims nor serves
  history and is told of no file to put back (the relay takes an answer only from a role that
  writes); a device that waits for history only viewers' devices hold stops waiting and holds
  the group from what the window had; a file whose upload landed unseen is uploaded
  (`already_exists` from `PresignUploadRequest`, checked against the bytes in the bucket).
- **Open: deletions, order, the eviction floor and an object's version are not
  authenticated.** A tombstone is a row with no value, a row's seq is the server's, and an
  envelope binds neither a version nor what it replaces: a lying server can make member
  devices drop, re-order or roll back what they hold (it reads nothing that way). Closing it
  needs sealed tombstones and a version inside the value, which touches the server's model of
  a delete (`02-relay.md`).
- **Open: values carry no sender authentication.** Any key holder can seal a value under any
  author's id. The relay now refuses history from a role that cannot write; a per-device
  signature inside each value is the lasting answer.
- **Open: who is a member and whose a device is** are the server's word ("What the bound wrap
  does not close").
- **Open: a device that holds wraps it cannot open cannot ask again.** `RequestGroupKeys`
  refuses a device that holds any key row, so a device whose wraps were made by a device that
  has since been removed (the server hands no public key for it), or were sealed under a
  secret it no longer keeps, waits for good; its sync says `NoKey` for the group. Removing
  the device from the account and registering it again is the way out today.
- **Partly closed the same day, in the web client: what a remembered browser keeps.** The
  device secret and every row of the store are sealed at rest under a key the browser does
  not export, and unticking Remember or "Sign out and forget this browser" erases them
  (`frontend/react/README.md`). Open still: while the page is open the keys are in its memory
  and a script in the origin can have them unsealed; a non-extractable device key needs a
  `DeviceKey` seam whose `dh_bytes` can wait (`core/AGENTS.md`, "Still to come").

## Tests

- Unit: rotation batch rule (same key id, different wrapper ⇒ refused; unless that wrapper no
  longer stands ⇒ replaced); a fulfilment naming a key id the fulfiller does not hold ⇒ refused; wrapped key for a
  non-member device refused; `FulfilKeyRequest` from a non-holder refused; `ListDevices` omits a
  registered device with no key. Client core vectors: a request with a tag under the wrong secret
  or the wrong public key is not verified; the right one is.
- Integration: `MemberRemoved` deletes exactly that user's rows and pushes every other device
  once; two racing `PublishWrappedKeysRequest`s for the same key id end with one wrapper; a
  wrap a member left under the next key id before being removed, or before removing the device
  that published it, does not refuse the next rotation, and no copy of that generation is left;
  a generation every device holds, whose publisher was removed, is not given up to a batch that
  leaves a holder out, and key 1 is given up to nobody;
  a removed member whose key rows are still there (the event lost) lists no devices and no
  requests and fulfils nothing, and is not listed among the holders; removing a device pushes
  `rotate` once to each remaining holder of each group it held, and to nobody for a device that
  held nothing.
- `effecttest`: both push adapters, including ack loss.
- Client core against a server that lies (`core/src/facade/hostile_tests.rs`, `03-testing.md`
  F100 to F108; `core/src/keys.rs`, `core/src/keyring.rs`): a made-up parent and holder get no
  key and no sync answers a request; a request swapped under its id between the list and the
  tap is refused; a generation sealed by the server is taken by no holder and by no newcomer;
  a device the server adds to the holders opens no rotation; a store from before the second
  format still opens and takes what it had not fetched; a generation minted by a member who
  left is rotated away, and a rotation that cannot be published is said and stays due.
