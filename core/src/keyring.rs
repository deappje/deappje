//! The group keys a device holds, by group and key id, and the wrap that
//! moves one to another device (`docs/01-deappje/02-device.md`, "Key
//! exchange protocol"). A device's keyring holds every key id of a group,
//! so old objects stay readable after a rotation.
//!
//! A wrap is HPKE from the wrapping device's key to the receiving one's,
//! and since its second format it is **bound**: sealed in AuthPSK mode
//! under a secret both devices held before the wrap was made and the
//! server never had. Which secret is the wrap's [`Binding`]:
//!
//! - the group's own earlier generation ([`Binding::Chain`]): a rotation.
//!   A device that never held a key of the group neither makes nor opens
//!   the next one;
//! - the secret of the invite link the receiving device joined through
//!   ([`Binding::Invite`]);
//! - the secret in the pairing code the receiving device showed and the
//!   wrapping one scanned ([`Binding::Pairing`]);
//! - the parent group's key, for a subgroup ([`Binding::Parent`]);
//! - nothing, for the one wrap a device makes for itself
//!   ([`Binding::Own`]): its own device key is the proof.
//!
//! So the server, which names every device and hands over every public
//! key, can stage neither end of a wrap: a device it invents opens
//! nothing, and a wrap it makes is opened by nobody.
//!
//! ```text
//! wrapped = 0x02 ‖ kind ‖ what the kind names ‖ enc (32) ‖ ciphertext
//!   kind 0 own      (nothing)
//!   kind 1 chain    base key id (4, big-endian)
//!   kind 2 invite   invite id (16)
//!   kind 3 pairing  (nothing)
//!   kind 4 parent   parent group id (16) ‖ parent key id (4, big-endian)
//! plaintext = group key (32) ‖ roster (16 per user)
//! info = "deappje wrap 2" ‖ group ‖ key id ‖ recipient device ‖ wrapping device
//! aad = psk_id = everything before enc
//! psk = HKDF-SHA256(the shared secret, info = a label per kind ‖ what it is for)
//! ```
//!
//! The roster is what the wrapping device says about the key: the users
//! who, as far as it knows, have held it. It is what lets the device that
//! receives a generation see that someone who had it is gone
//! (`facade/rotation.rs`).
//!
//! The first format (eighty bytes: enc ‖ ciphertext, HPKE Auth mode, no
//! shared secret) is what every wrap was before 2027-01-01. It proves which
//! device key sealed it and nothing about that device, so it is opened
//! only where the device key is the proof: a wrap this device made for
//! itself.

use std::collections::BTreeMap;

use hkdf::Hkdf;
use sha2::Sha256;
use uuid::Uuid;
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::crypto::{CryptoError, hpke};
use crate::rng::CoreRng;
use crate::shell::DeviceKey;

/// A group key: 32 random bytes for one `(group_id, key_id)`.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct GroupKey([u8; 32]);

impl GroupKey {
    /// A new key from the generator.
    pub fn mint(rng: &mut CoreRng) -> GroupKey {
        GroupKey(rng.bytes32())
    }

    /// From its bytes (an unwrap, a restore from the local store).
    pub fn from_bytes(bytes: [u8; 32]) -> GroupKey {
        GroupKey(bytes)
    }

    /// The bytes.
    pub fn bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

impl std::fmt::Debug for GroupKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("GroupKey(..)")
    }
}

/// What a wrap is for: the key's group and id, the device it is wrapped
/// for and the device wrapping it. Both ends must agree on all four: they
/// are HPKE's `info` (group ‖ key id ‖ recipient device ‖ wrapping device,
/// each id its 16 bytes, the key id four bytes big-endian; the second
/// format puts its label in front).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WrapIds {
    /// The key's group.
    pub group_id: Uuid,
    /// The key's generation.
    pub key_id: u32,
    /// The device the copy is wrapped for (`wrapped_key.device_id`).
    pub device_id: Uuid,
    /// The device that wraps (`wrapped_key.wrapped_by_device`).
    pub wrapped_by_device: Uuid,
}

impl WrapIds {
    /// The HPKE `info` of the first format.
    pub fn info(&self) -> Vec<u8> {
        let mut info = self.group_id.as_bytes().to_vec();
        info.extend_from_slice(&self.key_id.to_be_bytes());
        info.extend_from_slice(self.device_id.as_bytes());
        info.extend_from_slice(self.wrapped_by_device.as_bytes());
        info
    }

    /// The HPKE `info` of the second format.
    fn info_v2(&self) -> Vec<u8> {
        let mut info = INFO_V2.to_vec();
        info.extend_from_slice(&self.info());
        info
    }
}

/// The length of a wrap in the first format: the encapsulated key, the
/// group key and the tag.
pub const LEGACY_LEN: usize = hpke::ENC_LEN + 32 + 16;
/// The first byte of a wrap in the second format.
pub const WRAP_V2: u8 = 0x02;
const INFO_V2: &[u8] = b"deappje wrap 2";

const KIND_OWN: u8 = 0;
const KIND_CHAIN: u8 = 1;
const KIND_INVITE: u8 = 2;
const KIND_PAIRING: u8 = 3;
const KIND_PARENT: u8 = 4;

/// What a wrap says it is bound to, read off its first bytes without a
/// key: which secret the receiving device must hold to open it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Binding {
    /// The wrapping device is the receiving one: no shared secret, its own
    /// device key is the proof.
    Own,
    /// An earlier generation of the same group, held by both.
    Chain {
        /// The generation.
        base_key_id: u32,
    },
    /// The secret of the invite the receiving device joined through.
    Invite {
        /// The invite.
        invite_id: Uuid,
    },
    /// The secret in the receiving device's pairing code.
    Pairing,
    /// A generation of the parent group's key, held by both.
    Parent {
        /// The parent.
        group_id: Uuid,
        /// The generation.
        key_id: u32,
    },
}

impl Binding {
    /// The wrap's head: the version, the kind and what the kind names.
    /// The AEAD's associated data and the PSK's id, so a wrap cannot be
    /// given another head.
    fn head(&self) -> Vec<u8> {
        let mut head = vec![WRAP_V2];
        match self {
            Binding::Own => head.push(KIND_OWN),
            Binding::Chain { base_key_id } => {
                head.push(KIND_CHAIN);
                head.extend_from_slice(&base_key_id.to_be_bytes());
            }
            Binding::Invite { invite_id } => {
                head.push(KIND_INVITE);
                head.extend_from_slice(invite_id.as_bytes());
            }
            Binding::Pairing => head.push(KIND_PAIRING),
            Binding::Parent { group_id, key_id } => {
                head.push(KIND_PARENT);
                head.extend_from_slice(group_id.as_bytes());
                head.extend_from_slice(&key_id.to_be_bytes());
            }
        }
        head
    }

    /// The binding a wrap in the second format names, and how long its
    /// head is.
    fn parse(wrapped: &[u8]) -> Option<(Binding, usize)> {
        let (&version, rest) = wrapped.split_first()?;
        let (&kind, rest) = rest.split_first()?;
        if version != WRAP_V2 {
            return None;
        }
        let uuid = |at: usize| rest.get(at..at + 16).and_then(|b| Uuid::from_slice(b).ok());
        let number = |at: usize| rest.get(at..at + 4).and_then(|b| b.try_into().ok()).map(u32::from_be_bytes);
        Some(match kind {
            KIND_OWN => (Binding::Own, 2),
            KIND_CHAIN => (Binding::Chain { base_key_id: number(0)? }, 6),
            KIND_INVITE => (Binding::Invite { invite_id: uuid(0)? }, 18),
            KIND_PAIRING => (Binding::Pairing, 2),
            KIND_PARENT => (Binding::Parent { group_id: uuid(0)?, key_id: number(16)? }, 22),
            _ => return None,
        })
    }
}

/// A wrap as its first bytes describe it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WrapForm {
    /// The first format: HPKE Auth mode, nothing shared.
    Legacy,
    /// The second format, with what it is bound to.
    Bound(Binding),
}

impl WrapForm {
    /// The form of a wrap, or none for bytes that are neither. A wrap of
    /// the first format is exactly [`LEGACY_LEN`] bytes and starts with
    /// an X25519 public key, which can be any byte; one of the second is
    /// never that long.
    pub fn of(wrapped: &[u8]) -> Option<WrapForm> {
        if wrapped.len() == LEGACY_LEN {
            return Some(WrapForm::Legacy);
        }
        Binding::parse(wrapped).map(|(binding, _)| WrapForm::Bound(binding))
    }
}

/// The secret a bound wrap is sealed under, as the device that holds it
/// hands it over: the one its [`Binding`] names.
#[derive(Clone, Copy)]
pub enum Shared<'a> {
    /// [`Binding::Own`]: none.
    Own,
    /// [`Binding::Chain`]: the base generation's key.
    Chain {
        /// The generation.
        base_key_id: u32,
        /// Its key.
        key: &'a GroupKey,
    },
    /// [`Binding::Invite`]: the invite's secret.
    Invite {
        /// The invite.
        invite_id: Uuid,
        /// The sixteen bytes of its link.
        secret: &'a [u8; 16],
    },
    /// [`Binding::Pairing`]: the receiving device's pairing secret.
    Pairing {
        /// The thirty-two bytes of its code.
        secret: &'a [u8; 32],
    },
    /// [`Binding::Parent`]: a generation of the parent's key.
    Parent {
        /// The parent.
        group_id: Uuid,
        /// The generation.
        key_id: u32,
        /// Its key.
        key: &'a GroupKey,
    },
}

impl Shared<'_> {
    /// What the wrap will say it is bound to.
    pub fn binding(&self) -> Binding {
        match self {
            Shared::Own => Binding::Own,
            Shared::Chain { base_key_id, .. } => Binding::Chain { base_key_id: *base_key_id },
            Shared::Invite { invite_id, .. } => Binding::Invite { invite_id: *invite_id },
            Shared::Pairing { .. } => Binding::Pairing,
            Shared::Parent { group_id, key_id, .. } => Binding::Parent { group_id: *group_id, key_id: *key_id },
        }
    }

    /// The pre-shared key: HKDF-SHA256 over the secret, with a label per
    /// kind and what the secret is used for here, so one secret makes a
    /// different key for every group, generation and device it binds.
    fn psk(&self, ids: &WrapIds) -> Option<[u8; 32]> {
        let (secret, mut info): (&[u8], Vec<u8>) = match self {
            Shared::Own => return None,
            Shared::Chain { base_key_id, key } => {
                let mut info = b"deappje wrap 2 chain".to_vec();
                info.extend_from_slice(&base_key_id.to_be_bytes());
                (key.bytes(), info)
            }
            Shared::Invite { invite_id, secret } => {
                let mut info = b"deappje wrap 2 invite".to_vec();
                info.extend_from_slice(invite_id.as_bytes());
                (*secret, info)
            }
            Shared::Pairing { secret } => (*secret, b"deappje wrap 2 pairing".to_vec()),
            Shared::Parent { group_id, key_id, key } => {
                let mut info = b"deappje wrap 2 parent".to_vec();
                info.extend_from_slice(group_id.as_bytes());
                info.extend_from_slice(&key_id.to_be_bytes());
                (key.bytes(), info)
            }
        };
        info.extend_from_slice(ids.group_id.as_bytes());
        info.extend_from_slice(ids.device_id.as_bytes());
        let mut psk = [0u8; 32];
        Hkdf::<Sha256>::new(None, secret).expand(&info, &mut psk).expect("32 bytes of HKDF output");
        Some(psk)
    }
}

/// What a wrap held.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unwrapped {
    /// The key.
    pub key: GroupKey,
    /// Who has held it, as the wrapping device says; empty when it says
    /// nothing (the first format, an older generation handed to a
    /// newcomer).
    pub roster: Vec<Uuid>,
}

/// Wraps `key` for the device `ids.device_id`, whose public key is
/// `recipient_pk`, as `sender`, the device `ids.wrapped_by_device`, bound
/// to `shared`: what `PublishWrappedKeys` and `FulfilKeyRequest` carry.
/// `roster` is who has held the key as far as the sender knows.
pub fn wrap(key: &GroupKey, roster: &[Uuid], sender: &dyn DeviceKey, recipient_pk: &[u8; 32], ids: WrapIds, shared: Shared<'_>, rng: &mut CoreRng) -> Result<Vec<u8>, CryptoError> {
    let head = shared.binding().head();
    let mut plain = key.bytes().to_vec();
    for user in roster {
        plain.extend_from_slice(user.as_bytes());
    }
    let sealed = match shared.psk(&ids) {
        Some(mut psk) => {
            let sealed = hpke::seal_psk(sender, recipient_pk, &ids.info_v2(), &head, &plain, hpke::Psk { psk: &psk, id: &head }, rng);
            psk.zeroize();
            sealed
        }
        None => hpke::seal(sender, recipient_pk, &ids.info_v2(), &head, &plain, rng),
    };
    plain.zeroize();
    let mut wrapped = head;
    wrapped.extend_from_slice(&sealed?);
    Ok(wrapped)
}

/// Unwraps what [`wrap`] produced, as the device `ids.device_id`
/// (`recipient`), verifying it came from the device `ids.wrapped_by_device`,
/// whose public key is `sender_pk`, and that it was sealed under `shared`.
/// A wrap whose head names another binding than `shared` is not opened.
pub fn unwrap(wrapped: &[u8], recipient: &dyn DeviceKey, sender_pk: &[u8; 32], ids: WrapIds, shared: Shared<'_>) -> Result<Unwrapped, CryptoError> {
    let (binding, head_len) = Binding::parse(wrapped).ok_or(CryptoError::Length)?;
    if binding != shared.binding() {
        return Err(CryptoError::Authentication);
    }
    let (head, sealed) = wrapped.split_at(head_len);
    let mut plain = match shared.psk(&ids) {
        Some(mut psk) => {
            let plain = hpke::open_psk(recipient, sender_pk, &ids.info_v2(), head, sealed, hpke::Psk { psk: &psk, id: head });
            psk.zeroize();
            plain?
        }
        None => hpke::open(recipient, sender_pk, &ids.info_v2(), head, sealed)?,
    };
    let unwrapped = parse_plain(&plain);
    plain.zeroize();
    unwrapped
}

fn parse_plain(plain: &[u8]) -> Result<Unwrapped, CryptoError> {
    let (key, roster) = plain.split_at_checked(32).ok_or(CryptoError::Length)?;
    if roster.len() % 16 != 0 {
        return Err(CryptoError::Length);
    }
    let key: [u8; 32] = key.try_into().map_err(|_| CryptoError::Length)?;
    Ok(Unwrapped { key: GroupKey(key), roster: roster.chunks(16).filter_map(|c| Uuid::from_slice(c).ok()).collect() })
}

/// Unwraps a wrap of the first format (HPKE Auth mode, nothing shared):
/// the caller has decided that `sender_pk` alone is proof enough, which it
/// is only for this device's own key.
pub fn unwrap_legacy(wrapped: &[u8], recipient: &dyn DeviceKey, sender_pk: &[u8; 32], ids: WrapIds) -> Result<GroupKey, CryptoError> {
    let bytes = hpke::open(recipient, sender_pk, &ids.info(), b"", wrapped)?;
    let bytes: [u8; 32] = bytes.try_into().map_err(|_| CryptoError::Length)?;
    Ok(GroupKey(bytes))
}

/// A wrap of the first format, as every wrap was made before 2027-01-01:
/// for the tests that hold one.
#[cfg(test)]
pub(crate) fn wrap_legacy(key: &GroupKey, sender: &dyn DeviceKey, recipient_pk: &[u8; 32], ids: WrapIds, rng: &mut CoreRng) -> Result<Vec<u8>, CryptoError> {
    hpke::seal(sender, recipient_pk, &ids.info(), b"", key.bytes(), rng)
}

/// Every group key the device holds.
#[derive(Default)]
pub struct Keyring {
    keys: BTreeMap<(Uuid, u32), GroupKey>,
    /// The device each key came from: the one that wrapped it, or this
    /// one for a key it minted. None for a key kept before this was.
    wrappers: BTreeMap<(Uuid, u32), Uuid>,
    /// The keys a generation held here before another took its place.
    /// The server lets a generation whose publisher is gone give way to
    /// another device's under the same id (`02-device.md`, "Key
    /// rotation"); what was sealed under the first is still read with it,
    /// and nothing is sealed under it again.
    superseded: BTreeMap<(Uuid, u32), Vec<GroupKey>>,
}

impl Keyring {
    /// An empty keyring.
    pub fn new() -> Keyring {
        Keyring::default()
    }

    /// Holds a key; an existing one under the same ids is replaced (a
    /// re-received wrap of the same key is the same bytes).
    pub fn insert(&mut self, group_id: Uuid, key_id: u32, key: GroupKey) {
        self.keys.insert((group_id, key_id), key);
    }

    /// Holds a key that came from a device. Another key held under the
    /// same ids gives way to it and is kept for reading.
    pub fn insert_from(&mut self, group_id: Uuid, key_id: u32, key: GroupKey, wrapped_by_device: Uuid) {
        if let Some(before) = self.keys.insert((group_id, key_id), key.clone())
            && before != key
        {
            self.keep_superseded(group_id, key_id, before);
        }
        self.wrappers.insert((group_id, key_id), wrapped_by_device);
    }

    /// Keeps a key a generation held before, for reading.
    pub fn keep_superseded(&mut self, group_id: Uuid, key_id: u32, key: GroupKey) {
        let kept = self.superseded.entry((group_id, key_id)).or_default();
        if !kept.contains(&key) && self.keys.get(&(group_id, key_id)) != Some(&key) {
            kept.push(key);
        }
    }

    /// The device a key came from, when that is known.
    pub fn wrapper(&self, group_id: Uuid, key_id: u32) -> Option<Uuid> {
        self.wrappers.get(&(group_id, key_id)).copied()
    }

    /// The keys a generation held before the one it holds now.
    pub fn superseded(&self, group_id: Uuid, key_id: u32) -> &[GroupKey] {
        self.superseded.get(&(group_id, key_id)).map_or(&[], Vec::as_slice)
    }

    /// Opens a value sealed under a generation with `open`: under the key
    /// held, and failing that under each the generation held before. None
    /// when no key of the generation is held.
    pub fn open_with<T, E>(&self, group_id: Uuid, key_id: u32, open: impl Fn(&GroupKey) -> Result<T, E>) -> Option<Result<T, E>> {
        let first = open(self.get(group_id, key_id)?);
        if first.is_ok() {
            return Some(first);
        }
        Some(self.superseded(group_id, key_id).iter().find_map(|key| open(key).ok()).map_or(first, Ok))
    }

    /// The key of one generation.
    pub fn get(&self, group_id: Uuid, key_id: u32) -> Option<&GroupKey> {
        self.keys.get(&(group_id, key_id))
    }

    /// The group's newest key and its id: what a new value is sealed under.
    pub fn latest(&self, group_id: Uuid) -> Option<(u32, &GroupKey)> {
        self.keys
            .range((group_id, 0)..=(group_id, u32::MAX))
            .next_back()
            .map(|((_, key_id), key)| (*key_id, key))
    }

    /// The key ids held for a group, ascending.
    pub fn key_ids(&self, group_id: Uuid) -> Vec<u32> {
        self.keys.range((group_id, 0)..=(group_id, u32::MAX)).map(|((_, k), _)| *k).collect()
    }

    /// Whether the device holds any key of the group.
    pub fn holds(&self, group_id: Uuid) -> bool {
        self.latest(group_id).is_some()
    }

    /// Forgets a group's keys (the device left it, or started over).
    pub fn forget_group(&mut self, group_id: Uuid) {
        self.keys.retain(|(g, _), _| *g != group_id);
        self.wrappers.retain(|(g, _), _| *g != group_id);
        self.superseded.retain(|(g, _), _| *g != group_id);
    }

    /// The groups the device holds a key for.
    pub fn groups(&self) -> Vec<Uuid> {
        let mut out: Vec<Uuid> = self.keys.keys().map(|(g, _)| *g).collect();
        out.dedup();
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::shell::{DeviceKeyExt as _, SoftwareDeviceKey};

    #[test]
    fn a_wrap_reaches_its_device_from_its_sender_only() {
        let mut rng = CoreRng::from_seed([5; 32]);
        let key = GroupKey::mint(&mut rng);
        let previous = GroupKey::mint(&mut rng);
        let (g, d_a, d_b, d_c) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3), Uuid::from_u128(4));
        let a = SoftwareDeviceKey::generate(&mut rng);
        let b = SoftwareDeviceKey::generate(&mut rng);
        let c = SoftwareDeviceKey::generate(&mut rng);
        let ids = WrapIds { group_id: g, key_id: 2, device_id: d_b, wrapped_by_device: d_a };
        let shared = Shared::Chain { base_key_id: 1, key: &previous };
        let roster = [Uuid::from_u128(0xA), Uuid::from_u128(0xB)];
        let wrapped = wrap(&key, &roster, &a, &b.public_key(), ids, shared, &mut rng).unwrap();
        assert_eq!(WrapForm::of(&wrapped), Some(WrapForm::Bound(Binding::Chain { base_key_id: 1 })));
        assert_eq!(unwrap(&wrapped, &b, &a.public_key(), ids, shared).unwrap(), Unwrapped { key: key.clone(), roster: roster.to_vec() });
        assert!(unwrap(&wrapped, &c, &a.public_key(), WrapIds { device_id: d_c, ..ids }, shared).is_err(), "another device");
        assert!(unwrap(&wrapped, &b, &c.public_key(), WrapIds { wrapped_by_device: d_c, ..ids }, shared).is_err(), "another claimed sender");
        assert!(unwrap(&wrapped, &b, &a.public_key(), WrapIds { key_id: 3, ..ids }, shared).is_err(), "another key id");
        assert!(unwrap(&wrapped, &b, &a.public_key(), WrapIds { group_id: Uuid::from_u128(9), ..ids }, shared).is_err(), "another group");
        assert!(unwrap(&wrapped, &b, &a.public_key(), WrapIds { device_id: d_c, ..ids }, shared).is_err(), "the wrap names the recipient device");
    }

    #[test]
    fn a_bound_wrap_opens_only_under_the_secret_it_names() {
        let mut rng = CoreRng::from_seed([7; 32]);
        let key = GroupKey::mint(&mut rng);
        let (first, other) = (GroupKey::mint(&mut rng), GroupKey::mint(&mut rng));
        let (g, parent, d_a, d_b) = (Uuid::from_u128(1), Uuid::from_u128(8), Uuid::from_u128(2), Uuid::from_u128(3));
        let a = SoftwareDeviceKey::generate(&mut rng);
        let b = SoftwareDeviceKey::generate(&mut rng);
        let ids = WrapIds { group_id: g, key_id: 2, device_id: d_b, wrapped_by_device: d_a };
        let invite = Uuid::from_u128(0x1);
        let (link, pairing) = ([3u8; 16], [4u8; 32]);
        let every = [
            Shared::Chain { base_key_id: 1, key: &first },
            Shared::Invite { invite_id: invite, secret: &link },
            Shared::Pairing { secret: &pairing },
            Shared::Parent { group_id: parent, key_id: 5, key: &first },
        ];
        for (i, shared) in every.iter().enumerate() {
            let wrapped = wrap(&key, &[], &a, &b.public_key(), ids, *shared, &mut rng).unwrap();
            assert_ne!(wrapped.len(), LEGACY_LEN);
            assert_eq!(WrapForm::of(&wrapped), Some(WrapForm::Bound(shared.binding())));
            assert_eq!(unwrap(&wrapped, &b, &a.public_key(), ids, *shared).unwrap().key, key);
            // Every other kind of secret, and the same kind with another
            // secret or another name, opens nothing.
            for (j, wrong) in every.iter().enumerate() {
                if i != j {
                    assert!(unwrap(&wrapped, &b, &a.public_key(), ids, *wrong).is_err(), "{i} opened as {j}");
                }
            }
            let wrong = match shared {
                Shared::Chain { .. } => [Shared::Chain { base_key_id: 1, key: &other }, Shared::Chain { base_key_id: 3, key: &first }],
                Shared::Invite { .. } => [Shared::Invite { invite_id: invite, secret: &[9; 16] }, Shared::Invite { invite_id: Uuid::from_u128(0x2), secret: &link }],
                Shared::Pairing { .. } => [Shared::Pairing { secret: &[9; 32] }, Shared::Own],
                Shared::Parent { .. } => [Shared::Parent { group_id: parent, key_id: 5, key: &other }, Shared::Parent { group_id: Uuid::from_u128(9), key_id: 5, key: &first }],
                Shared::Own => unreachable!("not among them"),
            };
            for w in wrong {
                assert!(unwrap(&wrapped, &b, &a.public_key(), ids, w).is_err(), "{i} under another secret");
            }
            // A head rewritten to name another binding fails the seal.
            let mut relabelled = wrapped.clone();
            relabelled[1] = if relabelled[1] == KIND_PAIRING { KIND_OWN } else { KIND_PAIRING };
            let as_named = Binding::parse(&relabelled).map(|(b, _)| b);
            if as_named == Some(Binding::Own) {
                assert!(unwrap(&relabelled, &b, &a.public_key(), ids, Shared::Own).is_err(), "a bound wrap passed off as unbound");
            }
        }
        // The secret is tied to the group and the device it is used for:
        // the same invite's wrap for another device or group is another key.
        let wrapped = wrap(&key, &[], &a, &b.public_key(), ids, every[1], &mut rng).unwrap();
        assert!(unwrap(&wrapped, &b, &a.public_key(), WrapIds { group_id: Uuid::from_u128(9), ..ids }, every[1]).is_err());
    }

    #[test]
    fn a_devices_wrap_for_itself_needs_no_secret_and_the_first_format_is_told_apart() {
        let mut rng = CoreRng::from_seed([8; 32]);
        let key = GroupKey::mint(&mut rng);
        let (g, d_a) = (Uuid::from_u128(1), Uuid::from_u128(2));
        let a = SoftwareDeviceKey::generate(&mut rng);
        let ids = WrapIds { group_id: g, key_id: 1, device_id: d_a, wrapped_by_device: d_a };
        let wrapped = wrap(&key, &[Uuid::from_u128(0xA)], &a, &a.public_key(), ids, Shared::Own, &mut rng).unwrap();
        assert_eq!(WrapForm::of(&wrapped), Some(WrapForm::Bound(Binding::Own)));
        assert_eq!(unwrap(&wrapped, &a, &a.public_key(), ids, Shared::Own).unwrap(), Unwrapped { key: key.clone(), roster: vec![Uuid::from_u128(0xA)] });

        let old = wrap_legacy(&key, &a, &a.public_key(), ids, &mut rng).unwrap();
        assert_eq!(old.len(), LEGACY_LEN);
        assert_eq!(WrapForm::of(&old), Some(WrapForm::Legacy));
        assert_eq!(unwrap_legacy(&old, &a, &a.public_key(), ids).unwrap(), key);
        assert!(unwrap(&old, &a, &a.public_key(), ids, Shared::Own).is_err(), "the first format is not the second without a secret");
        assert!(unwrap_legacy(&wrapped, &a, &a.public_key(), ids).is_err(), "nor the other way");
        for junk in [&b""[..], &[WRAP_V2][..], &[WRAP_V2, 9, 0, 0][..], &[7u8; 40][..], &[WRAP_V2, KIND_CHAIN, 0][..]] {
            assert_eq!(WrapForm::of(junk), None, "{junk:?}");
        }
    }

    #[test]
    fn the_keyring_keeps_every_generation_and_knows_the_latest() {
        let mut rng = CoreRng::from_seed([6; 32]);
        let mut ring = Keyring::new();
        let (g, h) = (Uuid::from_u128(1), Uuid::from_u128(2));
        assert!(!ring.holds(g));
        let k1 = GroupKey::mint(&mut rng);
        let k2 = GroupKey::mint(&mut rng);
        ring.insert(g, 2, k2.clone());
        ring.insert(g, 1, k1.clone());
        ring.insert(h, 1, GroupKey::mint(&mut rng));
        assert_eq!(ring.latest(g), Some((2, &k2)));
        assert_eq!(ring.get(g, 1), Some(&k1));
        assert_eq!(ring.key_ids(g), vec![1, 2]);
        assert_eq!(ring.groups(), vec![g, h]);
        ring.forget_group(g);
        assert!(!ring.holds(g) && ring.holds(h));
    }

    #[test]
    fn a_key_that_gives_way_is_kept_for_reading_only() {
        let mut rng = CoreRng::from_seed([9; 32]);
        let mut ring = Keyring::new();
        let (g, d1, d2) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3));
        let (first, second) = (GroupKey::mint(&mut rng), GroupKey::mint(&mut rng));
        ring.insert_from(g, 2, first.clone(), d1);
        assert_eq!((ring.wrapper(g, 2), ring.superseded(g, 2).len()), (Some(d1), 0));
        ring.insert_from(g, 2, first.clone(), d1);
        assert!(ring.superseded(g, 2).is_empty(), "the same key again supersedes nothing");
        ring.insert_from(g, 2, second.clone(), d2);
        assert_eq!(ring.get(g, 2), Some(&second), "what is sealed from here on is under the new one");
        assert_eq!((ring.wrapper(g, 2), ring.superseded(g, 2)), (Some(d2), &[first.clone()][..]));
        // A value sealed under either is opened; under neither, not.
        let sealed_under = |key: &GroupKey| key.clone();
        for key in [&first, &second] {
            let wanted = sealed_under(key);
            assert_eq!(ring.open_with(g, 2, |k| if *k == wanted { Ok(1) } else { Err(()) }), Some(Ok(1)));
        }
        assert_eq!(ring.open_with(g, 2, |_| Err::<u8, ()>(())), Some(Err(())));
        assert_eq!(ring.open_with(g, 3, |_| Ok::<u8, ()>(1)), None, "no key of that generation");
        ring.forget_group(g);
        assert!(ring.superseded(g, 2).is_empty() && ring.wrapper(g, 2).is_none());
    }
}
