//! The key exchange over `device`'s contract (`docs/01-deappje/02-device.md`):
//! the first key of a group, wrapped for the device that minted it; a key
//! request from a device that holds nothing, verified by the approver
//! through the tag of the invite it came through, the pairing code it
//! showed, or the parent's key it holds; the fulfilment, one wrap per key
//! id the approver holds; the rotation after a removal, one publisher per
//! key id, the loser adopting; and receiving: every wrap for this device
//! opened under the secret it is bound to, refused and surfaced when a
//! known device offers another key.
//!
//! The server names every device and hands over every public key, so
//! nothing here rests on its word: a wrap is made and opened under a
//! secret the two devices held before (`crate::keyring`), and a wrap that
//! names none this device holds is not opened, whoever it says it is
//! from.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use uuid::Uuid;

use crate::api::{ApiError, Code};
use crate::crypto::CryptoError;
use crate::invite::InviteSecret;
use crate::keyring::{Binding, GroupKey, Keyring, Shared, WrapForm, WrapIds, unwrap, unwrap_legacy, wrap};
use crate::rng::CoreRng;
use crate::shell::{DeviceKey, DeviceKeyExt as _};
use crate::trust::{PinMismatch, Pins, fingerprint};

/// A device as another member sees it: what wrapping for it needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceInfo {
    /// The device.
    pub id: Uuid,
    /// Its user.
    pub user_id: Uuid,
    /// Its X25519 public key, 32 bytes.
    pub public_key: Vec<u8>,
    /// `ios`, `android` or `web`.
    pub platform: String,
}

/// An open key request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyRequest {
    /// The request.
    pub id: Uuid,
    /// The group.
    pub group_id: Uuid,
    /// The device asking.
    pub device: DeviceInfo,
    /// The invite it came through, if one.
    pub invite_id: Option<Uuid>,
    /// `HMAC-SHA256(invite secret, device public key)`, when it came
    /// through an invite.
    pub invite_tag: Vec<u8>,
    /// When it was made.
    pub created_at_ms: i64,
}

/// One copy of a group key, wrapped for one device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WrappedKey {
    /// The row.
    pub id: Uuid,
    /// The group.
    pub group_id: Uuid,
    /// The key generation.
    pub key_id: u32,
    /// The device it is wrapped for.
    pub device_id: Uuid,
    /// The HPKE output.
    pub wrapped: Vec<u8>,
    /// The device that wrapped it.
    pub wrapped_by_device: Uuid,
    /// That device's public key; empty when it is gone.
    pub wrapped_by_public_key: Vec<u8>,
}

/// One wrap of a published key, for one device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WrapFor {
    /// The device.
    pub device_id: Uuid,
    /// The HPKE output.
    pub wrapped: Vec<u8>,
}

/// `device` as the key exchange calls it. Every call names the calling
/// device; the caller's user is the session's.
#[allow(async_fn_in_trait)] // the core's own seam
pub trait Devices {
    /// The calling device, by the id it minted; a repeat refreshes.
    async fn register_device(&self, device_id: Uuid, public_key: [u8; 32], platform: &str) -> Result<(), ApiError>;
    /// The devices holding a key for the group; the caller must hold one.
    async fn list_devices(&self, device_id: Uuid, group_id: Uuid) -> Result<Vec<DeviceInfo>, ApiError>;
    /// Asks the holders for the group's keys.
    async fn request_group_keys(&self, device_id: Uuid, group_id: Uuid, invite_id: Option<Uuid>, invite_tag: Option<[u8; 32]>) -> Result<KeyRequest, ApiError>;
    /// The open requests in the groups the caller holds a key for.
    async fn list_key_requests(&self, device_id: Uuid) -> Result<Vec<KeyRequest>, ApiError>;
    /// Hands the requesting device the keys, one wrap per key id.
    async fn fulfil_key_request(&self, device_id: Uuid, request_id: Uuid, keys: Vec<(u32, Vec<u8>)>) -> Result<(), ApiError>;
    /// Publishes one key wrapped for each listed device; answers what
    /// landed.
    async fn publish_wrapped_keys(&self, device_id: Uuid, group_id: Uuid, key_id: u32, wraps: Vec<WrapFor>) -> Result<Vec<WrappedKey>, ApiError>;
    /// Every key wrapped for the calling device, or those of one group.
    async fn get_wrapped_keys(&self, device_id: Uuid, group_id: Option<Uuid>) -> Result<Vec<WrappedKey>, ApiError>;
}

/// What the exchange did, for the shell to render.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyEvent {
    /// A key was received and is in the keyring.
    Received {
        /// The group.
        group_id: Uuid,
        /// The generation.
        key_id: u32,
        /// The device that wrapped it, which has held it.
        from: Uuid,
        /// Who else has held it, as that device says.
        roster: Vec<Uuid>,
    },
    /// A wrap was not opened: its wrapping device is gone, its bytes are
    /// not a wrap, it was not made for this device, or it is bound to
    /// nothing this device holds (a wrap nobody who shares a secret with
    /// this device made). It is tried again at the next sync.
    Unopenable {
        /// The group.
        group_id: Uuid,
        /// The generation.
        key_id: u32,
    },
    /// A known device offered another public key: refused, and the
    /// person decides.
    Pin(PinMismatch),
    /// A generation this device held gave way on the server to another
    /// device's under the same id (its publisher was gone), and this
    /// device took the new one: what it seals from here on is under it,
    /// and what was sealed under the first is still read.
    Replaced {
        /// The group.
        group_id: Uuid,
        /// The generation.
        key_id: u32,
        /// The device that wrapped the new key.
        from: Uuid,
        /// Who else has held it, as that device says.
        roster: Vec<Uuid>,
    },
    /// A key this device minted was published.
    Published {
        /// The group.
        group_id: Uuid,
        /// The generation.
        key_id: u32,
        /// The devices the wrap landed for.
        devices: Vec<Uuid>,
    },
    /// Another device published the generation first; this device adopted
    /// it.
    Adopted {
        /// The group.
        group_id: Uuid,
        /// The generation.
        key_id: u32,
    },
}

/// Why the exchange stopped.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyError {
    /// The server refused or could not be reached.
    Api(ApiError),
    /// A known device offers another key.
    Pin(PinMismatch),
    /// This device holds no key of the group.
    NoKey {
        /// The group.
        group_id: Uuid,
    },
    /// A public key handed over is not 32 bytes.
    PublicKey {
        /// The device.
        device_id: Uuid,
    },
    /// A wrap could not be made.
    Crypto(CryptoError),
}

impl fmt::Display for KeyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            KeyError::Api(e) => write!(f, "{e}"),
            KeyError::Pin(e) => write!(f, "{e}"),
            KeyError::NoKey { group_id } => write!(f, "no key of group {group_id}"),
            KeyError::PublicKey { device_id } => write!(f, "device {device_id}: public key is not 32 bytes"),
            KeyError::Crypto(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for KeyError {}

impl From<ApiError> for KeyError {
    fn from(e: ApiError) -> Self {
        KeyError::Api(e)
    }
}

/// What this device holds, beside its keyring, that a wrap for it may be
/// bound to: what it shares with a device it has never exchanged a key
/// with.
#[derive(Default)]
pub struct Held {
    /// Per group, the invite this device joined it through and that
    /// invite's secret, kept until the group's first keys are here.
    pub joined: BTreeMap<Uuid, (Uuid, InviteSecret)>,
    /// This device's pairing secret, once it has made its pairing code.
    pub pairing: Option<[u8; 32]>,
    /// A subgroup's parent, as this device first heard it.
    pub parents: BTreeMap<Uuid, Uuid>,
    /// The devices whose keys this device had pinned before the second
    /// wrap format came (2027-01-01): a wrap of the first format from one
    /// of them, under the key pinned then, is still opened, so a device
    /// that had not fetched a generation published before the change is
    /// not left without it. The set is written once and never grows: no
    /// device the server names later joins it.
    pub vouched: BTreeSet<Uuid>,
}

/// What became of one wrap.
enum Opened {
    /// It opened.
    Key(crate::keyring::Unwrapped),
    /// Its wrapping device offers another key than the one pinned.
    Pin(PinMismatch),
    /// It is bound to a key this device may yet receive in the same
    /// batch: an earlier generation, the parent's.
    Waits,
    /// It is not a wrap for this device under anything it holds.
    Refused,
}

/// A key request as the approver sees it: the fingerprint to compare with
/// the requesting device's screen, and whether its invite tag checks out
/// under an invite secret this device holds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingRequest {
    /// The request.
    pub request: KeyRequest,
    /// The requesting device's fingerprint, `xxxx-xxxx-xxxx`.
    pub fingerprint: String,
    /// `Some(true)` when the tag is the invite's over this key, `Some(false)`
    /// when it is not, `None` when the request names no invite or the
    /// device holds no secret for it.
    pub invite_verified: Option<bool>,
}

fn pk32(bytes: &[u8], device_id: Uuid) -> Result<[u8; 32], KeyError> {
    bytes.try_into().map_err(|_| KeyError::PublicKey { device_id })
}

/// The exchange, over this device's key, keyring and pins.
pub struct KeyExchange<'a> {
    /// This device.
    pub device_id: Uuid,
    /// Its key, behind the shell's seam.
    pub device_key: &'a dyn DeviceKey,
    /// The group keys.
    pub keyring: &'a mut Keyring,
    /// The public keys pinned per device.
    pub pins: &'a mut Pins,
    /// The generator.
    pub rng: &'a mut CoreRng,
}

impl KeyExchange<'_> {
    fn my_public_key(&self) -> [u8; 32] {
        self.device_key.public_key()
    }

    /// Registers this device (its id, its public key, the platform).
    pub async fn register<D: Devices>(&mut self, devices: &D, platform: &str) -> Result<(), KeyError> {
        Ok(devices.register_device(self.device_id, self.my_public_key(), platform).await?)
    }

    /// Wraps `key` for a device under what the two share, checking its
    /// public key against the pin. The pin is no proof of anything the
    /// server did not say: it only stops a key changing under an id this
    /// device has wrapped for before. What keeps the wrap from a device
    /// the server made up is `shared`.
    #[allow(clippy::too_many_arguments)] // a wrap's parts, each named
    fn wrap_for(&mut self, key: &GroupKey, roster: &[Uuid], group_id: Uuid, key_id: u32, device_id: Uuid, public_key: &[u8], shared: Shared<'_>) -> Result<Vec<u8>, KeyError> {
        let pk = pk32(public_key, device_id)?;
        self.pins.check(device_id, pk).map_err(KeyError::Pin)?;
        let ids = WrapIds { group_id, key_id, device_id, wrapped_by_device: self.device_id };
        wrap(key, roster, self.device_key, &pk, ids, shared, self.rng).map_err(KeyError::Crypto)
    }

    /// A group's first key: minted here, wrapped for this device, published
    /// as generation 1, held. `roster` is who holds it: the user making
    /// the group.
    pub async fn create_group_key<D: Devices>(&mut self, devices: &D, group_id: Uuid, roster: &[Uuid]) -> Result<Vec<KeyEvent>, KeyError> {
        let key = GroupKey::mint(self.rng);
        let me = self.device_id;
        let wrapped = self.wrap_for(&key, roster, group_id, 1, me, &self.my_public_key(), Shared::Own)?;
        let landed = devices.publish_wrapped_keys(me, group_id, 1, vec![WrapFor { device_id: me, wrapped }]).await?;
        self.keyring.insert_from(group_id, 1, key, me);
        Ok(vec![KeyEvent::Published { group_id, key_id: 1, devices: landed.iter().map(|k| k.device_id).collect() }])
    }

    /// Asks the group's holders for its keys, with the tag of the invite
    /// the device came through when it did.
    pub async fn request_keys<D: Devices>(&mut self, devices: &D, group_id: Uuid, invite: Option<(Uuid, &InviteSecret)>) -> Result<KeyRequest, KeyError> {
        let (invite_id, tag) = match invite {
            Some((id, secret)) => (Some(id), Some(secret.tag(&self.my_public_key()))),
            None => (None, None),
        };
        Ok(devices.request_group_keys(self.device_id, group_id, invite_id, tag).await?)
    }

    /// The open requests this device may answer, each with what the person
    /// needs to decide; `secret_of` finds the invite secret the device
    /// holds for an invite (the group's `invite_secret` objects).
    pub async fn pending_requests<D: Devices>(&self, devices: &D, secret_of: impl Fn(Uuid) -> Option<InviteSecret>) -> Result<Vec<PendingRequest>, KeyError> {
        pending_requests_for(self.device_id, devices, secret_of).await
    }
}

/// [`KeyExchange::pending_requests`] without the exchange: nothing of the
/// device's state is needed to list.
pub async fn pending_requests_for<D: Devices>(device_id: Uuid, devices: &D, secret_of: impl Fn(Uuid) -> Option<InviteSecret>) -> Result<Vec<PendingRequest>, KeyError> {
    Ok(pending_requests_of(device_id, devices.list_key_requests(device_id).await?, secret_of))
}

/// The requests of a listing as the approver sees them, this device's own
/// left out.
pub fn pending_requests_of(device_id: Uuid, requests: Vec<KeyRequest>, secret_of: impl Fn(Uuid) -> Option<InviteSecret>) -> Vec<PendingRequest> {
    requests
        .into_iter()
        .filter(|r| r.device.id != device_id)
        .map(|request| {
            let pk: Option<[u8; 32]> = request.device.public_key.as_slice().try_into().ok();
            let fingerprint = pk.map(|pk| fingerprint(&pk)).unwrap_or_default();
            let invite_verified = match (request.invite_id, pk) {
                (Some(invite_id), Some(pk)) => secret_of(invite_id).map(|s| s.verify(&pk, &request.invite_tag)),
                _ => None,
            };
            PendingRequest { request, fingerprint, invite_verified }
        })
        .collect()
}

impl KeyExchange<'_> {
    /// Hands the requesting device every key this device holds for the
    /// group, each bound to `shared`: the secret the caller established
    /// that the requesting device holds (its invite's, its pairing code's,
    /// the parent's key). The requester's key is pinned. `roster` goes
    /// with the latest generation: who has held it, as this device knows.
    pub async fn approve<D: Devices>(&mut self, devices: &D, request: &KeyRequest, shared: Shared<'_>, roster: &[Uuid]) -> Result<(), KeyError> {
        let group_id = request.group_id;
        let key_ids = self.keyring.key_ids(group_id);
        let Some(&latest) = key_ids.last() else { return Err(KeyError::NoKey { group_id }) };
        let mut keys = Vec::with_capacity(key_ids.len());
        for key_id in key_ids {
            let key = self.keyring.get(group_id, key_id).expect("listed").clone();
            let roster = if key_id == latest { roster } else { &[] };
            keys.push((key_id, self.wrap_for(&key, roster, group_id, key_id, request.device.id, &request.device.public_key, shared)?));
        }
        Ok(devices.fulfil_key_request(self.device_id, request.id, keys).await?)
    }

    /// A subgroup's key for devices that hold its parent's, without a
    /// request, as the device that adds their user does (`02-device.md`,
    /// "Subgroup trust is parent trust"). Every wrap is bound to `parent`,
    /// a generation of the parent's key: a device the server lists among
    /// the parent's holders and that holds no such key opens nothing.
    /// Only where `PublishWrappedKeysRequest` can hand over everything in
    /// one call: the subgroup has a single generation and this device
    /// published it (one publisher per key id, and a later generation
    /// lands only for a holder of the one before, so two generations
    /// cannot go together and a device left with the first alone could
    /// never ask for the second). Otherwise nothing is published and the
    /// devices ask. Answers the devices the key landed for.
    pub async fn publish_to<D: Devices>(&mut self, devices: &D, group_id: Uuid, to: &[DeviceInfo], parent: Shared<'_>, roster: &[Uuid]) -> Result<Vec<Uuid>, KeyError> {
        let key_ids = self.keyring.key_ids(group_id);
        let [key_id] = key_ids[..] else { return Ok(Vec::new()) };
        if to.is_empty() || !matches!(parent, Shared::Parent { .. }) {
            return Ok(Vec::new());
        }
        let mine = devices.get_wrapped_keys(self.device_id, Some(group_id)).await?;
        if !mine.iter().any(|k| k.key_id == key_id && k.device_id == self.device_id && k.wrapped_by_device == self.device_id) {
            return Ok(Vec::new());
        }
        let key = self.keyring.get(group_id, key_id).expect("listed").clone();
        let mut wraps = Vec::with_capacity(to.len());
        for d in to {
            // A device whose key is not the one pinned is left to ask, and
            // to a person.
            if let Ok(wrapped) = self.wrap_for(&key, roster, group_id, key_id, d.id, &d.public_key, parent) {
                wraps.push(WrapFor { device_id: d.id, wrapped });
            }
        }
        if wraps.is_empty() {
            return Ok(Vec::new());
        }
        match devices.publish_wrapped_keys(self.device_id, group_id, key_id, wraps).await {
            Ok(landed) => Ok(landed.into_iter().map(|k| k.device_id).collect()),
            // Another device published this generation after all.
            Err(e) if e.code == Code::FailedPrecondition => Ok(Vec::new()),
            Err(e) => Err(e.into()),
        }
    }

    /// Takes every wrap for this device (of one group, or all) into the
    /// keyring: each opened under the secret it is bound to.
    pub async fn receive<D: Devices>(&mut self, devices: &D, group_id: Option<Uuid>, held: &Held) -> Result<Vec<KeyEvent>, KeyError> {
        Ok(self.take(devices.get_wrapped_keys(self.device_id, group_id).await?, held))
    }

    /// [`KeyExchange::receive`] on wraps already fetched. A wrap bound to
    /// a key that arrives in the same batch (the generation before it, the
    /// parent's) is opened once that key is in, whatever order the server
    /// listed them in.
    ///
    /// A wrap of a generation already held is left alone when it comes
    /// from the device the held key came from. From another device it is
    /// a generation that gave way on the server (its publisher was gone,
    /// and another device published the id anew for every holder): it is
    /// opened like any wrap, and when it holds another key that key takes
    /// the generation's place here, as it has on every other device. One
    /// that does not open changes nothing.
    pub fn take(&mut self, wraps: Vec<WrappedKey>, held: &Held) -> Vec<KeyEvent> {
        let mut events = Vec::new();
        let mut waiting = wraps;
        waiting.sort_by_key(|k| (k.group_id, k.key_id));
        loop {
            let mut progressed = false;
            let mut still = Vec::new();
            for k in waiting {
                if let Some(mine) = self.keyring.get(k.group_id, k.key_id).cloned() {
                    if self.keyring.wrapper(k.group_id, k.key_id) == Some(k.wrapped_by_device) {
                        continue;
                    }
                    match self.open_one(&k, held) {
                        Opened::Key(unwrapped) => {
                            let replaced = unwrapped.key != mine;
                            self.keyring.insert_from(k.group_id, k.key_id, unwrapped.key, k.wrapped_by_device);
                            if replaced {
                                events.push(KeyEvent::Replaced { group_id: k.group_id, key_id: k.key_id, from: k.wrapped_by_device, roster: unwrapped.roster });
                                progressed = true;
                            }
                        }
                        Opened::Pin(mismatch) => events.push(KeyEvent::Pin(mismatch)),
                        Opened::Refused | Opened::Waits => {}
                    }
                    continue;
                }
                match self.open_one(&k, held) {
                    Opened::Key(unwrapped) => {
                        self.keyring.insert_from(k.group_id, k.key_id, unwrapped.key, k.wrapped_by_device);
                        events.push(KeyEvent::Received { group_id: k.group_id, key_id: k.key_id, from: k.wrapped_by_device, roster: unwrapped.roster });
                        progressed = true;
                    }
                    Opened::Pin(mismatch) => events.push(KeyEvent::Pin(mismatch)),
                    Opened::Refused => events.push(KeyEvent::Unopenable { group_id: k.group_id, key_id: k.key_id }),
                    Opened::Waits => still.push(k),
                }
            }
            waiting = still;
            if !progressed || waiting.is_empty() {
                break;
            }
        }
        for k in waiting {
            if self.keyring.get(k.group_id, k.key_id).is_none() {
                events.push(KeyEvent::Unopenable { group_id: k.group_id, key_id: k.key_id });
            }
        }
        events
    }

    /// Opens one wrap for this device, or says why not. The wrapping
    /// device's public key is the server's word, so it proves nothing by
    /// itself: the wrap must open under a secret this device shares with
    /// whoever made it, and the key is pinned only once it has.
    fn open_one(&mut self, k: &WrappedKey, held: &Held) -> Opened {
        let own = k.wrapped_by_device == self.device_id;
        // This device's own key is known here, not taken from the answer.
        let sender_pk = if own {
            self.my_public_key()
        } else {
            match pk32(&k.wrapped_by_public_key, k.wrapped_by_device) {
                Ok(pk) => pk,
                Err(_) => return Opened::Refused,
            }
        };
        if let Some(pinned) = self.pins.get(k.wrapped_by_device)
            && *pinned != sender_pk
        {
            return Opened::Pin(PinMismatch { device_id: k.wrapped_by_device, pinned: *pinned, offered: sender_pk });
        }
        let ids = WrapIds { group_id: k.group_id, key_id: k.key_id, device_id: self.device_id, wrapped_by_device: k.wrapped_by_device };
        let unwrapped = match WrapForm::of(&k.wrapped) {
            None => return Opened::Refused,
            // The first format proves the wrapping device's key and no
            // more: enough when that device is this one, or one whose key
            // was pinned here before any wrap was bound.
            Some(WrapForm::Legacy) if own || (held.vouched.contains(&k.wrapped_by_device) && self.pins.get(k.wrapped_by_device) == Some(&sender_pk)) => {
                unwrap_legacy(&k.wrapped, self.device_key, &sender_pk, ids).map(|key| crate::keyring::Unwrapped { key, roster: Vec::new() })
            }
            Some(WrapForm::Legacy) => return Opened::Refused,
            Some(WrapForm::Bound(binding)) => {
                let shared = match binding {
                    Binding::Own if own => Shared::Own,
                    Binding::Own => return Opened::Refused,
                    Binding::Chain { base_key_id } if base_key_id >= k.key_id => return Opened::Refused,
                    Binding::Chain { base_key_id } => match self.keyring.get(k.group_id, base_key_id) {
                        Some(key) => Shared::Chain { base_key_id, key },
                        None => return Opened::Waits,
                    },
                    Binding::Invite { invite_id } => match held.joined.get(&k.group_id) {
                        Some((joined, secret)) if *joined == invite_id => Shared::Invite { invite_id, secret: secret.bytes() },
                        _ => return Opened::Refused,
                    },
                    Binding::Pairing => match &held.pairing {
                        Some(secret) => Shared::Pairing { secret },
                        None => return Opened::Refused,
                    },
                    // Only the parent this device knows the group to have,
                    // and never the group itself.
                    Binding::Parent { group_id, .. } if group_id == k.group_id || held.parents.get(&k.group_id) != Some(&group_id) => return Opened::Refused,
                    Binding::Parent { group_id, key_id } => match self.keyring.get(group_id, key_id) {
                        Some(key) => Shared::Parent { group_id, key_id, key },
                        None => return Opened::Waits,
                    },
                };
                unwrap(&k.wrapped, self.device_key, &sender_pk, ids, shared)
            }
        };
        match unwrapped {
            Ok(unwrapped) => {
                // It opened: whoever holds this key made it. Remembered, so
                // that another key under the same id is told.
                self.pins.accept(k.wrapped_by_device, sender_pk);
                Opened::Key(unwrapped)
            }
            Err(_) => Opened::Refused,
        }
    }

    /// After a removal: mints the next generation and wraps it for every
    /// holder of the current one, this device included, each wrap bound
    /// to the generation this device holds as the latest: a device the
    /// server lists that never held it opens nothing. `roster` is who is
    /// a member now, which is who will have held the new key.
    ///
    /// Another device publishing the generation first is adopted instead.
    /// Where the generation is taken by wraps this device cannot open (a
    /// member published one that is no key, or left this device out), the
    /// one after it is tried, bound to the same generation, so a group is
    /// not held on a key by whoever got to the next id first; when that
    /// is refused as well the refusal is the answer, and nothing is said
    /// to have rotated.
    pub async fn rotate<D: Devices>(&mut self, devices: &D, group_id: Uuid, roster: &[Uuid], held: &Held) -> Result<Vec<KeyEvent>, KeyError> {
        let Some((current, base)) = self.keyring.latest(group_id).map(|(id, key)| (id, key.clone())) else { return Err(KeyError::NoKey { group_id }) };
        let holders = devices.list_devices(self.device_id, group_id).await?;
        let shared = Shared::Chain { base_key_id: current, key: &base };
        let mut events = Vec::new();
        let mut refusal = None;
        for next in [current + 1, current + 2] {
            let key = GroupKey::mint(self.rng);
            let mut wraps = Vec::with_capacity(holders.len());
            for d in &holders {
                wraps.push(WrapFor { device_id: d.id, wrapped: self.wrap_for(&key, roster, group_id, next, d.id, &d.public_key, shared)? });
            }
            match devices.publish_wrapped_keys(self.device_id, group_id, next, wraps).await {
                // Published when this device's own copy is the one it made:
                // a server that kept another publisher's rows took nothing.
                Ok(landed) if landed.iter().any(|k| k.device_id == self.device_id && k.wrapped_by_device == self.device_id) => {
                    self.keyring.insert_from(group_id, next, key, self.device_id);
                    events.push(KeyEvent::Published { group_id, key_id: next, devices: landed.iter().map(|k| k.device_id).collect() });
                    return Ok(events);
                }
                Ok(_) => refusal = Some(ApiError::new(Code::FailedPrecondition, format!("generation {next} is held by wraps another device made"))),
                Err(e) if e.code == Code::FailedPrecondition => {
                    events.extend(self.receive(devices, Some(group_id), held).await?);
                    if self.keyring.get(group_id, next).is_some() {
                        events.push(KeyEvent::Adopted { group_id, key_id: next });
                        return Ok(events);
                    }
                    refusal = Some(e);
                }
                Err(e) => return Err(e.into()),
            }
        }
        Err(KeyError::Api(refusal.expect("two attempts, each refused")))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::harness::{DeviceWakeup, DevicesModel, Role, block_on};
    use crate::keyring::{LEGACY_LEN, wrap_legacy};
    use crate::shell::SoftwareDeviceKey;

    struct Dev {
        id: Uuid,
        user: Uuid,
        key: SoftwareDeviceKey,
        keyring: Keyring,
        pins: Pins,
        rng: CoreRng,
        held: Held,
    }

    impl Dev {
        fn new(n: u8, user: u128, model: &DevicesModel) -> Dev {
            let mut rng = CoreRng::from_seed([n; 32]);
            let id = Uuid::from_u128(0xd000 + u128::from(n));
            let user = Uuid::from_u128(user);
            model.session(id, user);
            let key = SoftwareDeviceKey::generate(&mut rng);
            let pairing = rng.bytes32();
            let mut dev = Dev { id, user, key, keyring: Keyring::new(), pins: Pins::new(), rng, held: Held { pairing: Some(pairing), ..Held::default() } };
            let platform = if n.is_multiple_of(2) { "ios" } else { "android" };
            block_on(dev.kx().register(model, platform)).unwrap();
            dev
        }

        fn kx(&mut self) -> KeyExchange<'_> {
            KeyExchange { device_id: self.id, device_key: &self.key, keyring: &mut self.keyring, pins: &mut self.pins, rng: &mut self.rng }
        }

        fn receive(&mut self, model: &DevicesModel, group: Uuid) -> Vec<KeyEvent> {
            let held = std::mem::take(&mut self.held);
            let events = block_on(self.kx().receive(model, Some(group), &held)).unwrap();
            self.held = held;
            events
        }

        fn rotate(&mut self, model: &DevicesModel, group: Uuid, roster: &[Uuid]) -> Result<Vec<KeyEvent>, KeyError> {
            let held = std::mem::take(&mut self.held);
            let events = block_on(self.kx().rotate(model, group, roster, &held));
            self.held = held;
            events
        }

        /// Asks for the group's keys as a device that shows its pairing
        /// code, and `holder` approves it as one that scanned it.
        fn pair_with(&mut self, holder: &mut Dev, model: &DevicesModel, group: Uuid) {
            let request = block_on(self.kx().request_keys(model, group, None)).unwrap();
            let secret = self.held.pairing.expect("a pairing secret");
            block_on(holder.kx().approve(model, &request, Shared::Pairing { secret: &secret }, &[])).unwrap();
            let events = self.receive(model, group);
            assert!(events.iter().any(|e| matches!(e, KeyEvent::Received { .. })), "{events:?}");
        }
    }

    fn group() -> Uuid {
        Uuid::from_u128(0x6)
    }

    fn received(group_id: Uuid, key_id: u32, from: &Dev, roster: &[Uuid]) -> KeyEvent {
        KeyEvent::Received { group_id, key_id, from: from.id, roster: roster.to_vec() }
    }

    #[test]
    fn the_first_key_is_minted_wrapped_for_its_device_and_received() {
        let m = DevicesModel::new([1; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        m.add_member(g, a1.user, Role::Admin);
        let me = [a1.user];
        let events = block_on(a1.kx().create_group_key(&m, g, &me)).unwrap();
        assert_eq!(events, vec![KeyEvent::Published { group_id: g, key_id: 1, devices: vec![a1.id] }]);
        assert_eq!(a1.keyring.key_ids(g), vec![1]);
        assert_eq!(m.holders(g), vec![a1.id]);
        // The same device on a fresh keyring (a reinstall that kept its
        // device key) opens its own wrap.
        let held = a1.keyring.get(g, 1).unwrap().clone();
        a1.keyring = Keyring::new();
        assert_eq!(a1.receive(&m, g), vec![KeyEvent::Received { group_id: g, key_id: 1, from: a1.id, roster: me.to_vec() }]);
        assert_eq!(a1.keyring.get(g, 1), Some(&held));
        assert!(a1.receive(&m, g).is_empty(), "nothing new");
    }

    #[test]
    fn a_request_through_an_invite_is_verified_approved_and_the_keys_land() {
        let m = DevicesModel::new([2; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut b1 = Dev::new(2, 2, &m);
        m.add_member(g, a1.user, Role::Admin);
        m.add_member(g, b1.user, Role::Member);
        block_on(a1.kx().create_group_key(&m, g, &[])).unwrap();
        let invite_id = Uuid::from_u128(0x1);
        let secret = InviteSecret::mint(&mut a1.rng);
        let request = block_on(b1.kx().request_keys(&m, g, Some((invite_id, &secret)))).unwrap();
        b1.held.joined.insert(g, (invite_id, secret.clone()));
        assert_eq!(request.device.id, b1.id);
        assert_eq!(m.take_wakeups(a1.id), vec![DeviceWakeup::KeyRequest { group_id: g, request_id: request.id }]);

        let right = secret.clone();
        let pending = block_on(a1.kx().pending_requests(&m, |id| (id == invite_id).then(|| right.clone()))).unwrap();
        assert_eq!(pending.len(), 1);
        assert_eq!(pending[0].fingerprint, fingerprint(&b1.key.public_key()));
        assert_eq!(pending[0].invite_verified, Some(true));
        let wrong = InviteSecret::mint(&mut a1.rng);
        let pending_wrong = block_on(a1.kx().pending_requests(&m, |_| Some(wrong.clone()))).unwrap();
        assert_eq!(pending_wrong[0].invite_verified, Some(false), "a tag under another secret");
        let pending_none = block_on(a1.kx().pending_requests(&m, |_| None)).unwrap();
        assert_eq!(pending_none[0].invite_verified, None, "no secret held: nothing vouches");
        assert!(block_on(b1.kx().pending_requests(&m, |_| None)).unwrap().is_empty(), "a non-holder sees none");

        let roster = [a1.user, b1.user];
        block_on(a1.kx().approve(&m, &pending[0].request, Shared::Invite { invite_id, secret: secret.bytes() }, &roster)).unwrap();
        assert_eq!(m.open_requests(g), 0);
        assert_eq!(m.take_wakeups(b1.id), vec![DeviceWakeup::Keys { group_id: g }]);
        assert_eq!(b1.receive(&m, g), vec![received(g, 1, &a1, &roster)]);
        assert_eq!(b1.keyring.get(g, 1), a1.keyring.get(g, 1), "the same key");
        assert_eq!(a1.pins.get(b1.id), Some(&b1.key.public_key()), "the approver pinned the requester");
        assert_eq!(b1.pins.get(a1.id), Some(&a1.key.public_key()), "the requester pinned the approver");
        assert_eq!(block_on(b1.kx().request_keys(&m, g, None)).unwrap_err(), KeyError::Api(ApiError::new(Code::FailedPrecondition, "the device already holds a key for this group")));
    }

    #[test]
    fn a_viewer_approves_only_its_own_device() {
        let m = DevicesModel::new([3; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut c1 = Dev::new(3, 3, &m);
        let mut c2 = Dev::new(4, 3, &m);
        let mut b1 = Dev::new(2, 2, &m);
        m.add_member(g, a1.user, Role::Admin);
        m.add_member(g, c1.user, Role::Viewer);
        m.add_member(g, b1.user, Role::Member);
        block_on(a1.kx().create_group_key(&m, g, &[])).unwrap();
        c1.pair_with(&mut a1, &m, g);
        let b1_req = block_on(b1.kx().request_keys(&m, g, None)).unwrap();
        let b1_secret = b1.held.pairing.unwrap();
        assert!(matches!(block_on(c1.kx().approve(&m, &b1_req, Shared::Pairing { secret: &b1_secret }, &[])), Err(KeyError::Api(ApiError { code: Code::PermissionDenied, .. }))));
        c2.pair_with(&mut c1, &m, g);
        assert_eq!(c2.keyring.get(g, 1), a1.keyring.get(g, 1));
    }

    #[test]
    fn a_rotation_reaches_every_holder_and_the_loser_adopts() {
        let m = DevicesModel::new([4; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut b1 = Dev::new(2, 2, &m);
        let mut c1 = Dev::new(3, 3, &m);
        for d in [&a1, &b1, &c1] {
            m.add_member(g, d.user, Role::Member);
        }
        block_on(a1.kx().create_group_key(&m, g, &[])).unwrap();
        for d in [&mut b1, &mut c1] {
            d.pair_with(&mut a1, &m, g);
        }
        m.remove_member(g, c1.user);
        assert!(m.take_wakeups(b1.id).contains(&DeviceWakeup::Rotate { group_id: g }), "every remaining holder is told to rotate");
        let here = [a1.user, b1.user];
        let events = a1.rotate(&m, g, &here).unwrap();
        assert!(matches!(&events[..], [KeyEvent::Published { key_id: 2, devices, .. }] if devices.len() == 2), "{events:?}");
        assert_eq!(b1.receive(&m, g), vec![received(g, 2, &a1, &here)]);
        assert_eq!(b1.keyring.get(g, 2), a1.keyring.get(g, 2));
        assert!(c1.receive(&m, g).is_empty(), "the removed member's device gets nothing");
        assert_eq!(c1.keyring.key_ids(g), vec![1], "and keeps only what it had");

        // Both rotate at once: the second publisher of key 3 adopts.
        a1.rotate(&m, g, &here).unwrap();
        let events = b1.rotate(&m, g, &here).unwrap();
        assert!(events.contains(&KeyEvent::Adopted { group_id: g, key_id: 3 }), "{events:?}");
        assert_eq!(b1.keyring.get(g, 3), a1.keyring.get(g, 3));
        assert_eq!(a1.keyring.key_ids(g), vec![1, 2, 3], "every generation stays");
    }

    #[test]
    fn a_changed_key_under_a_known_device_is_refused_and_a_gone_wrapper_is_unopenable() {
        let m = DevicesModel::new([5; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut b1 = Dev::new(2, 2, &m);
        m.add_member(g, a1.user, Role::Admin);
        m.add_member(g, b1.user, Role::Member);
        block_on(a1.kx().create_group_key(&m, g, &[])).unwrap();
        b1.pair_with(&mut a1, &m, g);
        a1.rotate(&m, g, &[]).unwrap();
        // A hostile server reports another key for a1 before b1 opens the
        // rotation: refused, surfaced, nothing held.
        m.swap_public_key(a1.id, [7; 32]);
        let events = b1.receive(&m, g);
        assert!(matches!(&events[..], [KeyEvent::Pin(PinMismatch { device_id, .. })] if *device_id == a1.id), "{events:?}");
        assert_eq!(b1.keyring.key_ids(g), vec![1]);
        m.swap_public_key(a1.id, a1.key.public_key());
        assert_eq!(b1.receive(&m, g), vec![received(g, 2, &a1, &[])]);
        // a1 goes: a later wrap of its cannot be opened by a fresh keyring.
        m.remove_device(a1.id);
        b1.keyring = Keyring::new();
        let events = b1.receive(&m, g);
        assert_eq!(events, vec![KeyEvent::Unopenable { group_id: g, key_id: 1 }, KeyEvent::Unopenable { group_id: g, key_id: 2 }]);
    }

    /// A device the server made up: its id, its user, and a key the server
    /// holds the private half of.
    fn rogue(n: u8, user: Uuid, model: &DevicesModel) -> Dev {
        let mut rng = CoreRng::from_seed([0xE0 + n; 32]);
        let id = Uuid::from_u128(0xbad0 + u128::from(n));
        let key = SoftwareDeviceKey::generate(&mut rng);
        model.plant_device(id, user, key.public_key(), "web");
        Dev { id, user, key, keyring: Keyring::new(), pins: Pins::new(), rng, held: Held::default() }
    }

    /// Everything the server can try on a wrap it stores for a device whose
    /// private key it holds: every binding it can name, under secrets it
    /// can make up.
    fn opens_nothing(server: &Dev, wrapper: &Dev, wraps: &[WrappedKey]) {
        assert!(!wraps.is_empty(), "the server has something to try");
        let guess = GroupKey::from_bytes([0; 32]);
        for k in wraps {
            let ids = WrapIds { group_id: k.group_id, key_id: k.key_id, device_id: server.id, wrapped_by_device: wrapper.id };
            let pk = wrapper.key.public_key();
            assert_ne!(k.wrapped.len(), LEGACY_LEN, "no wrap leaves a device in the first format");
            assert!(unwrap_legacy(&k.wrapped, &server.key, &pk, ids).is_err());
            for shared in [
                Shared::Own,
                Shared::Pairing { secret: &[0; 32] },
                Shared::Invite { invite_id: Uuid::nil(), secret: &[0; 16] },
                Shared::Chain { base_key_id: k.key_id.saturating_sub(1), key: &guess },
                Shared::Parent { group_id: k.group_id, key_id: 1, key: &guess },
            ] {
                assert!(unwrap(&k.wrapped, &server.key, &pk, ids, shared).is_err(), "generation {} opened for a device that held none", k.key_id);
            }
        }
    }

    #[test]
    fn a_device_the_server_names_as_a_holder_opens_no_rotation() {
        let m = DevicesModel::new([6; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut b1 = Dev::new(2, 2, &m);
        m.add_member(g, a1.user, Role::Admin);
        m.add_member(g, b1.user, Role::Member);
        block_on(a1.kx().create_group_key(&m, g, &[])).unwrap();
        b1.pair_with(&mut a1, &m, g);

        // The server adds a device of its own to the group's holders, under
        // a member's user, with a row for generation 1 that is no wrap at
        // all: `ListDevices` names it, and the rotation wraps for it.
        let server = rogue(1, b1.user, &m);
        m.plant_wrap(g, 1, server.id, vec![1; 90], a1.id);
        let events = a1.rotate(&m, g, &[a1.user, b1.user]).unwrap();
        assert!(matches!(&events[..], [KeyEvent::Published { key_id: 2, devices, .. }] if devices.contains(&server.id)), "the wrap for it landed: {events:?}");
        // It holds the private key the wrap was made for and still opens
        // nothing: the wrap is bound to generation 1, which it never held.
        let mine: Vec<WrappedKey> = m.wraps_for(server.id).into_iter().filter(|k| k.key_id == 2).collect();
        opens_nothing(&server, &a1, &mine);
        // The real holder, which holds generation 1, opens its copy.
        assert_eq!(b1.receive(&m, g), vec![received(g, 2, &a1, &[a1.user, b1.user])]);
    }

    #[test]
    fn a_generation_the_server_made_is_taken_by_nobody() {
        let m = DevicesModel::new([7; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut b1 = Dev::new(2, 2, &m);
        m.add_member(g, a1.user, Role::Admin);
        m.add_member(g, b1.user, Role::Member);
        block_on(a1.kx().create_group_key(&m, g, &[])).unwrap();
        b1.pair_with(&mut a1, &m, g);

        // The server invents a device and seals a key of its own choosing
        // as generation 2 for b1, in every form it can make: it knows b1's
        // public key, every id, and the layout of a wrap.
        let mut server = rogue(2, a1.user, &m);
        let theirs = GroupKey::from_bytes([0x66; 32]);
        let ids = WrapIds { group_id: g, key_id: 2, device_id: b1.id, wrapped_by_device: server.id };
        let pk = b1.key.public_key();
        let guess = GroupKey::from_bytes([0; 32]);
        let mut forged = vec![wrap_legacy(&theirs, &server.key, &pk, ids, &mut server.rng).unwrap()];
        for shared in [
            Shared::Own,
            Shared::Pairing { secret: &[0; 32] },
            Shared::Invite { invite_id: Uuid::nil(), secret: &[0; 16] },
            Shared::Chain { base_key_id: 1, key: &guess },
            Shared::Chain { base_key_id: 2, key: &theirs },
            Shared::Chain { base_key_id: 7, key: &theirs },
            Shared::Parent { group_id: g, key_id: 1, key: &guess },
        ] {
            forged.push(wrap(&theirs, &[], &server.key, &pk, ids, shared, &mut server.rng).unwrap());
        }
        for wrapped in forged {
            m.plant_wrap(g, 2, b1.id, wrapped, server.id);
            assert_eq!(b1.receive(&m, g), vec![KeyEvent::Unopenable { group_id: g, key_id: 2 }]);
            assert_eq!(b1.keyring.key_ids(g), vec![1], "the server's key is not the group's");
            assert_eq!(b1.pins.get(server.id), None, "and a device that proved nothing is not remembered");
        }

        // The same to a device that holds nothing yet: a first key from
        // nobody it shares a secret with is no key. It asked through an
        // invite, and shows a pairing code; the server knows neither secret.
        let mut c1 = Dev::new(3, 3, &m);
        m.add_member(g, c1.user, Role::Member);
        let invite_id = Uuid::from_u128(0x1);
        let secret = InviteSecret::mint(&mut a1.rng);
        block_on(c1.kx().request_keys(&m, g, Some((invite_id, &secret)))).unwrap();
        c1.held.joined.insert(g, (invite_id, secret.clone()));
        let ids = WrapIds { group_id: g, key_id: 1, device_id: c1.id, wrapped_by_device: server.id };
        let pk = c1.key.public_key();
        let mut forged = vec![wrap_legacy(&theirs, &server.key, &pk, ids, &mut server.rng).unwrap()];
        for shared in [Shared::Own, Shared::Pairing { secret: &[0; 32] }, Shared::Invite { invite_id, secret: &[0; 16] }, Shared::Parent { group_id: g, key_id: 1, key: &guess }] {
            forged.push(wrap(&theirs, &[], &server.key, &pk, ids, shared, &mut server.rng).unwrap());
        }
        for wrapped in forged {
            m.plant_wrap(g, 1, c1.id, wrapped, server.id);
            assert_eq!(c1.receive(&m, g), vec![KeyEvent::Unopenable { group_id: g, key_id: 1 }]);
            assert!(c1.keyring.key_ids(g).is_empty());
        }
    }

    #[test]
    fn a_wrap_in_the_first_format_opens_only_as_the_devices_own() {
        let m = DevicesModel::new([8; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut b1 = Dev::new(2, 2, &m);
        m.add_member(g, a1.user, Role::Admin);
        m.add_member(g, b1.user, Role::Member);
        // A group made before 2027-01-01: generation 1, wrapped by its
        // maker for itself in the first format.
        let key = GroupKey::mint(&mut a1.rng);
        let ids = WrapIds { group_id: g, key_id: 1, device_id: a1.id, wrapped_by_device: a1.id };
        let old = wrap_legacy(&key, &a1.key, &a1.key.public_key(), ids, &mut a1.rng).unwrap();
        m.plant_wrap(g, 1, a1.id, old, a1.id);
        assert_eq!(a1.receive(&m, g), vec![KeyEvent::Received { group_id: g, key_id: 1, from: a1.id, roster: vec![] }], "its maker still opens it");
        assert_eq!(a1.keyring.get(g, 1), Some(&key));
        // The same format from another device is what a server could have
        // staged: not opened, even from a device this one has pinned since.
        let ids = WrapIds { group_id: g, key_id: 1, device_id: b1.id, wrapped_by_device: a1.id };
        let old = wrap_legacy(&key, &a1.key, &b1.key.public_key(), ids, &mut a1.rng).unwrap();
        m.plant_wrap(g, 1, b1.id, old, a1.id);
        b1.pins.accept(a1.id, a1.key.public_key());
        assert_eq!(b1.receive(&m, g), vec![KeyEvent::Unopenable { group_id: g, key_id: 1 }]);
        // From a device whose key was pinned before the second format came
        // it is still opened, under that key and no other: a generation
        // published before the change reaches a device that had not
        // fetched it.
        b1.held.vouched.insert(a1.id);
        m.swap_public_key(a1.id, [7; 32]);
        assert!(matches!(&b1.receive(&m, g)[..], [KeyEvent::Pin(_)]), "another key than the one pinned then");
        m.swap_public_key(a1.id, a1.key.public_key());
        assert_eq!(b1.receive(&m, g), vec![KeyEvent::Received { group_id: g, key_id: 1, from: a1.id, roster: vec![] }]);
        assert_eq!(b1.keyring.get(g, 1), Some(&key));
        // Nor does a server that says a wrap is the device's own get it
        // opened under a key it supplies: the device uses its own.
        let mut server = rogue(3, a1.user, &m);
        let theirs = GroupKey::from_bytes([0x66; 32]);
        let ids = WrapIds { group_id: g, key_id: 2, device_id: a1.id, wrapped_by_device: a1.id };
        let forged = wrap_legacy(&theirs, &server.key, &a1.key.public_key(), ids, &mut server.rng).unwrap();
        m.plant_wrap(g, 2, a1.id, forged, a1.id);
        m.swap_public_key(a1.id, server.key.public_key());
        assert_eq!(a1.receive(&m, g), vec![KeyEvent::Unopenable { group_id: g, key_id: 2 }]);
        assert_eq!(a1.keyring.key_ids(g), vec![1]);
    }

    #[test]
    fn a_generation_nobody_can_open_does_not_hold_the_rotation() {
        let m = DevicesModel::new([9; 32]);
        let g = group();
        let mut a1 = Dev::new(1, 1, &m);
        let mut b1 = Dev::new(2, 2, &m);
        let mut c1 = Dev::new(3, 3, &m);
        for d in [&a1, &b1, &c1] {
            m.add_member(g, d.user, Role::Member);
        }
        block_on(a1.kx().create_group_key(&m, g, &[])).unwrap();
        for d in [&mut b1, &mut c1] {
            d.pair_with(&mut a1, &m, g);
        }
        // c1, still a member, takes generation 2 with wraps that are no
        // key: nobody can open them, and the id is its.
        let junk = |d: &Dev| WrapFor { device_id: d.id, wrapped: vec![9; 100] };
        block_on(m.publish_wrapped_keys(c1.id, g, 2, vec![junk(&a1), junk(&b1), junk(&c1)])).unwrap();
        assert_eq!(a1.receive(&m, g), vec![KeyEvent::Unopenable { group_id: g, key_id: 2 }]);

        // While c1 is a member its generation stands on the server, so the
        // rotation goes to the id after it, bound to the last generation
        // everyone holds; b1 receives it across the gap.
        let here = [a1.user, b1.user, c1.user];
        let events = a1.rotate(&m, g, &here).unwrap();
        assert!(events.iter().any(|e| matches!(e, KeyEvent::Published { key_id: 3, .. })), "{events:?}");
        assert_eq!(a1.keyring.key_ids(g), vec![1, 3]);
        let events = b1.receive(&m, g);
        assert!(events.contains(&received(g, 3, &a1, &here)), "{events:?}");
        assert_eq!(b1.keyring.get(g, 3), a1.keyring.get(g, 3));

        // Once c1 is out, a generation it published holds its id for
        // nobody: the next rotation takes the id after the latest held.
        block_on(m.publish_wrapped_keys(c1.id, g, 4, vec![junk(&a1), junk(&b1), junk(&c1)])).unwrap();
        m.remove_member(g, c1.user);
        let events = b1.rotate(&m, g, &[a1.user, b1.user]).unwrap();
        assert!(matches!(&events[..], [KeyEvent::Published { key_id: 4, .. }]), "{events:?}");
        assert!(a1.receive(&m, g).contains(&received(g, 4, &b1, &[a1.user, b1.user])));

        // A device the publisher left out of a generation cannot publish
        // the one after it either (it holds no row of the one before): the
        // refusal is the answer, never a rotation that did not happen.
        let mut d1 = Dev::new(4, 4, &m);
        m.add_member(g, d1.user, Role::Member);
        d1.pair_with(&mut a1, &m, g);
        let key = GroupKey::mint(&mut a1.rng);
        let base = a1.keyring.get(g, 4).unwrap().clone();
        let only_b = a1.kx().wrap_for(&key, &[], g, 5, b1.id, &b1.key.public_key(), Shared::Chain { base_key_id: 4, key: &base }).unwrap();
        block_on(m.publish_wrapped_keys(a1.id, g, 5, vec![WrapFor { device_id: b1.id, wrapped: only_b }])).unwrap();
        let refused = d1.rotate(&m, g, &[]).unwrap_err();
        assert!(matches!(refused, KeyError::Api(ApiError { code: Code::FailedPrecondition, .. })), "{refused:?}");
        assert_eq!(d1.keyring.latest(g).map(|(id, _)| id), Some(4), "and nothing was taken for a key");
    }
}
