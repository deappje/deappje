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
the requesting device's public key (the requester reads it off their own screen), and a tap
wraps the keys and calls `FulfilKeyRequestRequest`. Three ways the holder's client verifies the
requesting device's public key before the tap, in order of how often they happen:

1. **Through an invite** (remote, the normal join and the rejoin after a lost phone). The invite
   link carries a secret in its URL fragment that the server never sees. The joiner's device
   attaches `invite_tag = HMAC-SHA256(secret, its public key)` to the request. The device that
   created the invite (or any device it shared the secret with inside the group, as an encrypted
   `invite_secret` object) recomputes the tag; a match proves the request came through that link
   and that the key is the one the joining device holds. A server cannot forge it.
2. **By QR scan** (same room: a user's own new device, a friend sitting next to them). The
   requesting device shows a QR whose text is `deappje://pair/<device id>/<SHA-256 of its public
   key, 64 hex>` (the core's `pairingCode`); the holder scans it and the core approves that
   device's pending requests whose public key hashes to it (`approvePairing`), refusing a
   mismatch. The whole hash, not the short fingerprint, so a swapped key is caught on 256 bits;
   the fingerprint a person reads is the start of the same hash.
3. **By comparing the code** over a channel the two people trust, as the fallback. Until compared
   the holder's client marks the device unverified and does not wrap.

There is no silent path, not even for the same user's devices: a server could insert a device row
under the victim's own user id and the victim's phone would wrap for it. The server cannot tell a
verified tap from automation; what it enforces is the trust rule below, and what the clients
enforce is that nothing is wrapped for a device whose key a person did not verify one of these
three ways.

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
one (`ListDevicesRequest` for a group lists key holders whose user is a member, nothing else). A device row the server
inserted on its own therefore never receives a key: it appears in no list a wrapping client
reads, and no person approves it. The first device in a group is the creator's, which mints key
1 and wraps it for itself.

**Subgroup trust is parent trust.** A device that holds the parent's key was verified by a person
when it joined the parent, so a subgroup needs no second verification: the device that adds a
member (`AddMemberRequest`, `02-group.md`) lists that user's holder devices on the parent
(`ListDevicesRequest`) and publishes the subgroup's keys wrapped for each of them at once, and a
holder's client fulfils a subgroup key request from a device that holds the parent's key without
a tap. The server checks nothing new: the wraps go through `PublishWrappedKeysRequest` under its
membership rule, and the "no silent path" rule above stays for top-level groups.

## Key exchange protocol (client core; the server relays bytes)

| Key | Where | Algorithm |
|---|---|---|
| device key | one X25519 keypair per device, generated on the device, private half in the Secure Enclave-backed keychain / Android Keystore / a non-extractable WebCrypto key; the public half is `device.public_key` | X25519 |
| group key | 32 random bytes per `(group_id, key_id)`, minted on a member's device | XChaCha20-Poly1305 for object values, random 24-byte nonce, associated data = `group_id`, `id` and the value's plaintext header (`type`, `schema_version`, `key_id`) so nobody can re-label a ciphertext |
| blob key | 32 random bytes per file, stored with the file's slot, hash and size inside the owning object's value | XChaCha20-Poly1305 over the file; unchanged by rotation, so a holder re-uploads the same bytes to the same key |

A wrap (`wrapped_key.wrapped`) is HPKE (RFC 9180) in **Auth mode**: DHKEM(X25519, HKDF-SHA256),
HKDF-SHA256, ChaCha20-Poly1305, sender = the wrapping device's static key, recipient = the target
device's public key, `info` = `group_id ‖ key_id ‖ device_id ‖ wrapped_by_device`. Auth mode
makes the recipient verify which device produced the wrap, matching `wrapped_by_device`. A new
holder receives one wrap per `key_id`, so a new member gets the full history.

Trust in the client core: the fingerprint shown at approval is SHA-256 of the device public key
as a short code; a device **pins** the public key of every device it has wrapped for or received
from, and a different key under a known device id is refused and surfaced (a changed safety
number), which is what stops a server from swapping a holder's public key before a rotation.
Kratos sessions authorise API calls and carry no key material. Crates: `hpke`,
`chacha20poly1305`, both wasm-capable.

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
