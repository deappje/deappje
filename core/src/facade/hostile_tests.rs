//! The server as the adversary (`docs/01-deappje/03-testing.md`, F100 to
//! F106): it names the devices, hands over the public keys, lists the
//! members and the groups, stores every wrap and answers every request,
//! and here it lies about each. What it must never come to hold is a
//! group key, and what no device must take from it is a key of its own
//! making. Each test plays it through the models' hostile calls
//! (`DevicesModel`: `plant_device`, `plant_wrap`, `plant_request`,
//! `swap_request_device`, `swap_public_key`, `wraps_for`; `ModelServer`:
//! `lie_parent`, `hide_member`) and then tries, with the private key of
//! the device it made up, everything on the wraps it was handed.

use uuid::Uuid;

use super::derived_tests::{ANNA, BOB, CARL, Device, NOON, join, tap, two_in_a_group};
use super::*;
use crate::approval::ApprovalError;
use crate::harness::{ModelServer, WINDOW_MS, block_on};
use crate::keyring::{Binding, GroupKey, LEGACY_LEN, Shared, WrapForm, WrapIds, unwrap, unwrap_legacy, wrap, wrap_legacy};
use crate::keys::{Devices as _, WrapFor};
use crate::pairing::PairingError;
use crate::shell::SoftwareDeviceKey;

/// A device the server made up: an id, a user it claims, and a key pair
/// the server holds both halves of.
struct Rogue {
    id: Uuid,
    key: SoftwareDeviceKey,
    rng: CoreRng,
}

impl Rogue {
    fn new(server: &ModelServer, n: u8, user: Uuid) -> Rogue {
        let mut rng = CoreRng::from_seed([0xE0 + n; 32]);
        let key = SoftwareDeviceKey::generate(&mut rng);
        let id = Uuid::from_u128(0xBAD0 + u128::from(n));
        server.devices.plant_device(id, user, key.public_key(), "web");
        Rogue { id, key, rng }
    }

    /// The wraps real devices made for this one, for a group.
    fn handed(&self, server: &ModelServer, group: Uuid) -> Vec<crate::keys::WrappedKey> {
        server.devices.wraps_for(self.id).into_iter().filter(|k| k.group_id == group && k.wrapped_by_device != self.id && WrapForm::of(&k.wrapped).is_some()).collect()
    }

    /// Everything the server can try on the wraps it was handed for a
    /// group: it holds the private key each was made for, knows every id
    /// and the layout, and can name any binding; what it lacks is every
    /// secret a binding stands for. Answers how many wraps it tried.
    fn opens_nothing(&self, server: &ModelServer, group: Uuid) -> usize {
        let handed = self.handed(server, group);
        let guess = GroupKey::from_bytes([0; 32]);
        for k in &handed {
            let ids = WrapIds { group_id: k.group_id, key_id: k.key_id, device_id: self.id, wrapped_by_device: k.wrapped_by_device };
            let pk: [u8; 32] = k.wrapped_by_public_key.as_slice().try_into().expect("a real device wrapped it");
            assert_ne!(k.wrapped.len(), LEGACY_LEN, "no wrap leaves a device in the first format");
            assert!(unwrap_legacy(&k.wrapped, &self.key, &pk, ids).is_err());
            let named = match WrapForm::of(&k.wrapped) {
                Some(WrapForm::Bound(binding)) => binding,
                other => panic!("a bound wrap, not {other:?}"),
            };
            assert_ne!(named, Binding::Own, "a device wraps unbound for itself only");
            let as_named = match named {
                Binding::Chain { base_key_id } => Shared::Chain { base_key_id, key: &guess },
                Binding::Invite { invite_id } => Shared::Invite { invite_id, secret: &[0; 16] },
                Binding::Parent { group_id, key_id } => Shared::Parent { group_id, key_id, key: &guess },
                Binding::Pairing | Binding::Own => Shared::Pairing { secret: &[0; 32] },
            };
            for shared in [as_named, Shared::Own, Shared::Pairing { secret: &[0; 32] }, Shared::Invite { invite_id: Uuid::nil(), secret: &[0; 16] }, Shared::Chain { base_key_id: 1, key: &guess }] {
                assert!(unwrap(&k.wrapped, &self.key, &pk, ids, shared).is_err(), "generation {} of {group} opened for a device the server made up", k.key_id);
            }
        }
        handed.len()
    }
}

fn device(d: &Device) -> Uuid {
    block_on(d.core.device_id())
}

/// The key generation the group's newest row on the server is sealed
/// under.
fn newest_key_id(server: &ModelServer, g: Uuid) -> u32 {
    let log = server.relay.log(g);
    let newest = log.iter().rev().find_map(|e| e.value.as_ref()).expect("a live row");
    crate::envelope::Envelope::peek(newest).unwrap().key_id
}

fn post(text: &str) -> ObjectBody {
    ObjectBody::Post(Post { text: text.into() })
}

// ---- F100: a subgroup's request is answered by a person ----

#[test]
fn f100_a_request_is_never_answered_on_the_servers_word_that_its_device_holds_a_parent() {
    let (server, a, b, g) = two_in_a_group();
    let other = block_on(a.core.create_group(None)).unwrap();
    a.sync();

    // The finding as it was found. The server names a parent for a group
    // Anna's phone holds (another group it holds, then the group itself),
    // makes up a request for that group from a device of its own, and
    // lists that device among the "parent's" holders. Anna's phone syncs
    // and lists its requests, as every phone does by itself.
    let rogue = Rogue::new(&server, 1, BOB);
    server.devices.plant_wrap(other, 1, rogue.id, vec![1; 90], device(&a));
    server.devices.plant_wrap(g, 1, rogue.id, vec![1; 90], device(&a));
    let request = server.devices.plant_request(g, rogue.id, None, Vec::new());
    for parent in [other, g] {
        server.lie_parent(g, Some(parent));
        a.sync();
        let pending = block_on(a.core.pending_key_requests()).unwrap();
        assert_eq!(server.devices.open_requests(g), 1, "nothing answered it");
        assert_eq!(rogue.handed(&server, g).len(), 0, "and nothing was wrapped");
        // It waits for a person like any other, and a person's tap hands it
        // nothing either: a group whose key is here takes no parent on the
        // server's later word, so there is nothing to seal its keys under.
        let shown = pending.iter().find(|r| r.request_id == request).expect("listed for a person");
        assert!(shown.needs_pairing);
        assert_eq!(tap(&a, shown), Err(ApprovalError::NeedsPairing { device_id: rogue.id }));
        assert_eq!(rogue.handed(&server, g).len(), 0);
    }
    server.lie_parent(g, None);

    // A real subgroup, a real member of it, and the server's device listed
    // among the parent's holders under that member's name. No sync answers
    // its request.
    let sub = block_on(a.core.create_group(Some(g))).unwrap();
    a.create(sub, None, ObjectBody::GroupProfile(GroupProfile { name: "Side".into(), ..Default::default() }));
    a.sync();
    block_on(a.core.add_member(sub, BOB, "member".into())).unwrap();
    // Adding Bob wrapped the subgroup's key for every device the server
    // listed as his on the parent, its own among them: under the parent's
    // key, which it does not hold.
    assert_eq!(rogue.opens_nothing(&server, sub), 1, "the wrap for it landed, and is closed to it");
    assert_eq!(b.sync().keys_received, vec![sub], "Bob's phone, which holds the parent's key, opens its copy");

    let another = Rogue::new(&server, 2, BOB);
    server.devices.plant_wrap(g, 1, another.id, vec![1; 90], device(&a));
    let request = server.devices.plant_request(sub, another.id, None, Vec::new());
    a.sync();
    b.sync();
    assert_eq!(server.devices.open_requests(sub), 1, "no sync answers a subgroup's request");
    assert_eq!(another.handed(&server, sub).len(), 0);
    // Shown to a person, and tapped by one who did not look: what goes
    // out is sealed under the parent's key, so the device the server made
    // up holds wraps it cannot open.
    let pending = block_on(a.core.pending_key_requests()).unwrap();
    let shown = pending.iter().find(|r| r.request_id == request).unwrap();
    assert!(!shown.needs_pairing);
    tap(&a, shown).unwrap();
    assert_eq!(another.opens_nothing(&server, sub), 1);
}

// ---- F101: what is approved is what the screen showed ----

#[test]
fn f101_an_approval_is_of_the_device_and_key_the_screen_showed() {
    let (server, a, _b, g) = two_in_a_group();
    let c = Device::new(&server, 3, CARL, NOON);
    let link = block_on(a.core.create_invite(g, "member".into(), 0, 0)).unwrap();
    a.sync();
    let joined = block_on(c.core.join(link)).unwrap();
    let pending = block_on(a.core.pending_key_requests()).unwrap();
    let shown = pending.iter().find(|r| r.request_id == joined.request_id).unwrap().clone();
    assert_eq!((shown.device_id, shown.fingerprint.clone(), shown.invite_verified, shown.needs_pairing), (device(&c), block_on(c.core.fingerprint()), Some(true), false));

    // Between the list and the tap the server puts a device of its own
    // under the request's id. The person approves what the screen shows.
    let rogue = Rogue::new(&server, 1, CARL);
    server.devices.swap_request_device(shown.request_id, rogue.id);
    assert_eq!(tap(&a, &shown), Err(ApprovalError::Changed { device_id: device(&c), shown: shown.fingerprint.clone(), offered: crate::trust::fingerprint(&rogue.key.public_key()) }));
    assert_eq!(rogue.handed(&server, g).len(), 0, "nothing was wrapped for the server's key");
    assert_eq!(server.devices.open_requests(g), 1, "and the request stands");
    server.devices.swap_request_device(shown.request_id, device(&c));

    // Or it keeps the device and offers another key for it.
    let real = c.key.public_key();
    server.devices.swap_public_key(device(&c), rogue.key.public_key());
    assert!(matches!(tap(&a, &shown), Err(ApprovalError::Changed { .. })));
    assert!(server.devices.wraps_for(device(&c)).is_empty());
    server.devices.swap_public_key(device(&c), real);

    // The screen said the invite vouched; a shell that hands back another
    // verdict than the request has now is refused the same way, so a tap
    // is never of more than was shown.
    assert!(matches!(block_on(a.core.approve_key_request(shown.request_id, shown.device_id, shown.fingerprint.clone(), None)), Err(ApprovalError::Changed { .. })));
    assert!(matches!(block_on(a.core.approve_key_request(shown.request_id, shown.device_id, "aaaa-aaaa-aaaa".into(), shown.invite_verified)), Err(ApprovalError::Changed { .. })));
    assert_eq!(block_on(a.core.approve_key_request(Uuid::from_u128(404), shown.device_id, shown.fingerprint.clone(), shown.invite_verified)), Err(ApprovalError::Gone));

    // As shown, it goes: to Carl's phone, under the invite's secret.
    tap(&a, &shown).unwrap();
    for k in server.devices.wraps_for(device(&c)) {
        assert!(matches!(WrapForm::of(&k.wrapped), Some(WrapForm::Bound(Binding::Invite { .. }))));
    }
    assert_eq!(c.sync().keys_received, vec![g]);
    assert_eq!(tap(&a, &shown), Err(ApprovalError::Gone), "answered: nothing is left to approve");

    // A failure that is not a refusal of the request says what failed.
    let d = Device::new(&server, 4, Uuid::from_u128(0xD0), NOON);
    let link = block_on(a.core.create_invite(g, "member".into(), 0, 0)).unwrap();
    a.sync();
    block_on(d.core.join(link)).unwrap();
    let shown = block_on(a.core.pending_key_requests()).unwrap().remove(0);
    server.set_outage(true);
    assert!(matches!(tap(&a, &shown), Err(ApprovalError::Failed { ref kind, code: Some(ref code), .. }) if kind == "api" && code == "unavailable"));
    server.set_outage(false);
    tap(&a, &shown).unwrap();
}

// ---- F102: a generation the server stages ----

#[test]
fn f102_a_generation_the_server_made_is_taken_by_no_holder() {
    let (server, a, b, g) = two_in_a_group();
    a.create(g, None, post("before"));
    a.sync();
    b.sync();

    // The server invents a device and seals a key of its own choosing as
    // generation 2 for each holder: it knows their public keys, every id
    // and the layout of a wrap. It does so in every form it can make.
    let mut rogue = Rogue::new(&server, 1, ANNA);
    let theirs = GroupKey::from_bytes([0x66; 32]);
    let guess = GroupKey::from_bytes([0; 32]);
    for target in [&a, &b] {
        let ids = WrapIds { group_id: g, key_id: 2, device_id: device(target), wrapped_by_device: rogue.id };
        let pk = target.key.public_key();
        let mut forged = vec![wrap_legacy(&theirs, &rogue.key, &pk, ids, &mut rogue.rng).unwrap()];
        for shared in [Shared::Own, Shared::Pairing { secret: &[0; 32] }, Shared::Invite { invite_id: Uuid::nil(), secret: &[0; 16] }, Shared::Chain { base_key_id: 1, key: &guess }, Shared::Chain { base_key_id: 2, key: &theirs }, Shared::Parent { group_id: g, key_id: 1, key: &guess }] {
            forged.push(wrap(&theirs, &[ANNA, BOB], &rogue.key, &pk, ids, shared, &mut rogue.rng).unwrap());
        }
        for wrapped in forged {
            server.devices.plant_wrap(g, 2, device(target), wrapped, rogue.id);
            let report = target.sync();
            assert!(report.keys_received.is_empty() && report.keys_rotated.is_empty(), "{report:?}");
            assert!(report.pin_alerts.is_empty(), "a device that proved nothing is not remembered, so it raises no alarm later");
        }
    }
    // Both go on writing under the key only members hold.
    a.create(g, None, post("after"));
    a.sync();
    assert_eq!(newest_key_id(&server, g), 1);
    b.create(g, None, post("and Bob"));
    b.sync();
    assert_eq!(newest_key_id(&server, g), 1);
    a.sync();
    assert_eq!(block_on(a.core.list_objects(g)).len(), block_on(b.core.list_objects(g)).len());
}

#[test]
fn f102_a_device_the_server_adds_to_the_holders_opens_no_rotation() {
    let (server, a, b, g) = two_in_a_group();
    let c = Device::new(&server, 3, CARL, NOON);
    join(&a, &c, g);
    b.sync();

    // The server wants a rotation it can read. It leaves Carl out of the
    // member list, so the next holder to sync mints a generation, and it
    // lists a device of its own among the group's holders, so that
    // generation is wrapped for it.
    let rogue = Rogue::new(&server, 1, BOB);
    server.devices.plant_wrap(g, 1, rogue.id, vec![1; 90], device(&a));
    server.hide_member(g, CARL, true);
    let report = a.sync();
    assert_eq!(report.keys_rotated, vec![g], "{report:?}");
    // The wrap for it landed. It is sealed under generation 1, which the
    // server never held: the new key is as closed to it as the old.
    assert_eq!(rogue.opens_nothing(&server, g), 1);
    // The real holders, Carl's phone included (it is still a member),
    // open theirs.
    assert_eq!(b.sync().keys_received, vec![g]);
    assert_eq!(c.sync().keys_received, vec![g]);
    a.create(g, None, post("under the second key"));
    a.sync();
    assert_eq!(newest_key_id(&server, g), 2);
    b.sync();
    c.sync();
    assert_eq!(block_on(c.core.list_objects(g)).len(), block_on(a.core.list_objects(g)).len());
}

// ---- F103: a device that holds nothing yet ----

#[test]
fn f103_a_first_key_is_taken_only_from_who_shares_a_secret_with_the_device() {
    let (server, a, _b, g) = two_in_a_group();
    let mut rogue = Rogue::new(&server, 1, ANNA);
    let theirs = GroupKey::from_bytes([0x66; 32]);
    let guess = GroupKey::from_bytes([0; 32]);
    let mut stage = |target: &Device, invite: Uuid| -> Vec<Vec<u8>> {
        let ids = WrapIds { group_id: g, key_id: 1, device_id: device(target), wrapped_by_device: rogue.id };
        let pk = target.key.public_key();
        let mut forged = vec![wrap_legacy(&theirs, &rogue.key, &pk, ids, &mut rogue.rng).unwrap()];
        for shared in [Shared::Own, Shared::Pairing { secret: &[0; 32] }, Shared::Invite { invite_id: invite, secret: &[0; 16] }, Shared::Parent { group_id: g, key_id: 1, key: &guess }] {
            forged.push(wrap(&theirs, &[], &rogue.key, &pk, ids, shared, &mut rogue.rng).unwrap());
        }
        forged
    };

    // Carl's phone joins through a link. Before anyone approves it, the
    // server answers the request itself: a "first key" of its own, from a
    // device of its own. Carl's phone knows the link's secret and takes a
    // key only from someone else who does.
    let c = Device::new(&server, 3, CARL, NOON);
    let link = block_on(a.core.create_invite(g, "member".into(), 0, 0)).unwrap();
    a.sync();
    let joined = block_on(c.core.join(link)).unwrap();
    // The server relays the request, so it knows which invite it names;
    // what it does not know is that invite's secret.
    let invite_id = block_on(server.devices.list_key_requests(device(&a))).unwrap().into_iter().find(|r| r.id == joined.request_id).and_then(|r| r.invite_id).expect("the request names its invite");
    for wrapped in stage(&c, invite_id) {
        server.devices.plant_wrap(g, 1, device(&c), wrapped, rogue.id);
        let report = block_on(c.core.sync()).unwrap();
        assert!(report.keys_received.is_empty(), "{report:?}");
        assert!(!block_on(c.core.list_groups()).unwrap()[0].holds_keys);
        // The wraps are there and closed: the phone waits, and says so.
        assert_eq!(report.failures, vec![SyncFailure { group_id: Some(g), kind: SyncFailureKind::NoKey }]);
    }
    // Nothing of Carl's was written under the server's key: he could write
    // nothing at all.
    assert!(matches!(block_on(c.core.create_object(g, None, post("hello"))), Err(CoreError::NoKey { .. })));

    // Anna's new phone, which came through no link: it shows a pairing
    // code, and takes a first key only from a device that read it.
    let a2 = Device::new(&server, 4, ANNA, NOON);
    a2.sync();
    let code = block_on(a2.core.pairing_code());
    for wrapped in stage(&a2, Uuid::nil()) {
        server.devices.plant_wrap(g, 1, device(&a2), wrapped, rogue.id);
        assert!(block_on(a2.core.sync()).unwrap().keys_received.is_empty());
    }
    // The scan's wrap replaces nothing the server planted (the row is
    // there), so play it as it goes when the server only listens: a third
    // phone, paired by its code, opens what Anna's phone sealed for it
    // under the code's secret, and a code with another secret would not
    // have opened it.
    let a3 = Device::new(&server, 5, ANNA, NOON);
    a3.sync();
    let code3 = block_on(a3.core.pairing_code());
    assert_ne!(code, code3);
    let forged = format!("{}/{}", code3.rsplit_once('/').unwrap().0, "00".repeat(32));
    assert_eq!(block_on(a.core.approve_pairing(forged)).unwrap().len(), 1, "a code with the right key and the wrong secret approves");
    assert!(block_on(a3.core.sync()).unwrap().keys_received.is_empty(), "and the phone takes none of it: whoever made that wrap did not read its screen");
}

// ---- F104: what was made before wraps were bound ----

#[test]
fn f104_a_store_from_before_bound_wraps_still_opens_and_takes_the_generations_it_had_not_fetched() {
    let (server, a, b, g) = two_in_a_group();
    let seen = a.create(g, None, post("made before"));
    a.sync();
    b.sync();
    // Bob's phone as it was before 2027-01-01: its keys and the key it had
    // pinned for Anna's phone in the storage, and no record of a wrap
    // format. Opened by this core, it keeps reading what it held.
    b.storage.delete("v".to_owned());
    assert!(b.storage.keys("p/".to_owned()).contains(&format!("p/{}", device(&a))));
    let reopened = b.reopened(&server);
    assert!(block_on(reopened.read_object(g, seen)).is_some(), "the group still opens");
    assert_eq!(b.storage.get("v".to_owned()).map(|v| v.len()), Some(1 + 16 * b.storage.keys("p/".to_owned()).len()));

    // A generation Anna's phone published before the change, which Bob's
    // had not fetched: a wrap in the first format, from a device whose key
    // Bob's phone had pinned then. It is still taken.
    let second = GroupKey::from_bytes([0x22; 32]);
    let ids = WrapIds { group_id: g, key_id: 2, device_id: device(&b), wrapped_by_device: device(&a) };
    let mut rng = CoreRng::from_seed([0x51; 32]);
    let old = wrap_legacy(&second, &*a.key, &b.key.public_key(), ids, &mut rng).unwrap();
    server.devices.plant_wrap(g, 2, device(&b), old, device(&a));
    let report = block_on(reopened.sync()).unwrap();
    assert_eq!(report.keys_received, vec![g], "{report:?}");

    // The same from a device the server names now is not: the set of
    // devices a first-format wrap is opened from was closed when this
    // core first opened the store. A store that starts under this core
    // opens none from anyone but itself.
    let mut rogue = Rogue::new(&server, 1, ANNA);
    let theirs = GroupKey::from_bytes([0x66; 32]);
    let ids = WrapIds { group_id: g, key_id: 3, device_id: device(&b), wrapped_by_device: rogue.id };
    let forged = wrap_legacy(&theirs, &rogue.key, &b.key.public_key(), ids, &mut rogue.rng).unwrap();
    server.devices.plant_wrap(g, 3, device(&b), forged, rogue.id);
    assert!(block_on(reopened.sync()).unwrap().keys_received.is_empty());
    let c = Device::new(&server, 3, CARL, NOON);
    assert_eq!(c.storage.get("v".to_owned()), Some(vec![crate::keyring::WRAP_V2]), "a new store vouches for nobody");
}

// ---- F105: the rotation after a removal, when the one removed got there first ----

#[test]
fn f105_a_generation_minted_by_a_member_who_then_left_is_rotated_away() {
    let (server, a, b, g) = two_in_a_group();
    let c = Device::new(&server, 3, CARL, NOON);
    join(&a, &c, g);
    b.sync();
    a.sync();

    // Carl's phone mints generation 2 (any member may), for everyone. He
    // is removed before another phone has synced.
    block_on(c.core.rotate_keys(g)).unwrap();
    block_on(a.core.remove_member(g, CARL)).unwrap();
    // The next holder to sync receives a generation it has kept no company
    // with. It was minted by someone who is gone: it is rotated away, and
    // what is written from here on is under a key Carl never had.
    let report = b.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![g]), "{report:?}");
    b.create(g, None, post("after Carl"));
    b.sync();
    assert_eq!(newest_key_id(&server, g), 3);
    assert!(c.storage.keys(format!("k/{g}/")).iter().all(|k| !k.ends_with("/3")), "Carl's phone holds generations 1 and 2 only");
    // The other holder takes both generations and mints none: the newest
    // was minted by a member who is here, for the members who are here.
    let report = a.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![]), "{report:?}");
    a.sync();
    assert_eq!(block_on(a.core.list_objects(g)).len(), block_on(b.core.list_objects(g)).len());

    // A member who left after a generation was minted, before a holder
    // that did not mint it had synced: the wrap says who the key was for,
    // so that holder rotates too, and not only the phone that minted it.
    let d = Device::new(&server, 4, Uuid::from_u128(0xD0), NOON);
    join(&a, &d, g);
    b.sync();
    block_on(b.core.rotate_keys(g)).unwrap();
    block_on(d.core.leave_group(g)).unwrap();
    let report = a.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![g]), "{report:?}");

    // A device that holds a newer generation than its record is of (it
    // stopped between taking the key and noting who it was for, or kept
    // its record before wraps said): whoever it knew under the one before
    // is carried over, so someone gone since still brings a rotation.
    b.sync();
    let latest = b.storage.keys(format!("k/{g}/")).len() as u32;
    let mut record = (latest - 1).to_be_bytes().to_vec();
    for user in [ANNA, BOB, CARL] {
        record.extend_from_slice(user.as_bytes());
    }
    b.storage.put(format!("w/{g}"), record);
    let report = block_on(b.reopened(&server).sync()).unwrap();
    assert_eq!((report.keys_rotated.clone(), report.failed.len()), (vec![g], 0), "{report:?}");
}

#[test]
fn f105_a_rotation_that_cannot_be_published_is_said_and_stays_due() {
    let (server, a, b, g) = two_in_a_group();
    let c = Device::new(&server, 3, CARL, NOON);
    join(&a, &c, g);
    let d = Device::new(&server, 4, Uuid::from_u128(0xD0), NOON);
    join(&a, &d, g);
    b.sync();
    a.sync();

    // Carl's phone, while he is a member, takes the next two key ids with
    // wraps that are no key at all: nobody can open them, and while he is
    // a member the ids are his.
    let junk = |of: &Device| WrapFor { device_id: device(of), wrapped: vec![9; 100] };
    for key_id in [2, 3] {
        block_on(server.devices.publish_wrapped_keys(device(&c), g, key_id, vec![junk(&a), junk(&b), junk(&c), junk(&d)])).unwrap();
    }
    // Someone else leaves. The rotation is due and cannot be published: the
    // sync says so, names no rotation, and goes on; the group is still on
    // the key it was on, and the person's own call says the same.
    block_on(d.core.leave_group(g)).unwrap();
    for _ in 0..2 {
        let report = block_on(a.core.sync()).unwrap();
        assert!(report.keys_rotated.is_empty(), "{report:?}");
        assert!(matches!(&report.failures[..], [SyncFailure { group_id: Some(group), kind: SyncFailureKind::Refused { code, .. } }] if *group == g && code == "failed_precondition"), "due again at every sync: {report:?}");
        assert!(report.failed[0].contains("rotation"), "{report:?}");
    }
    assert!(matches!(block_on(a.core.rotate_keys(g)), Err(CoreError::Api { ref code, .. }) if code == "failed_precondition"));
    a.create(g, None, post("still under the first"));
    block_on(a.core.sync()).unwrap();
    assert_eq!(newest_key_id(&server, g), 1);

    // Carl is removed: a generation he published holds its id for nobody.
    // The rotation that was due goes through at the next sync, for the
    // members who are left.
    block_on(a.core.remove_member(g, CARL)).unwrap();
    let report = a.sync();
    assert_eq!(report.keys_rotated, vec![g], "{report:?}");
    a.create(g, None, post("under the second"));
    a.sync();
    assert_eq!(newest_key_id(&server, g), 2);
    let report = block_on(b.core.sync()).unwrap();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![]), "{report:?}");
    block_on(b.core.sync()).unwrap();
    assert_eq!(block_on(a.core.list_objects(g)).len(), block_on(b.core.list_objects(g)).len());
}

// ---- F106: a viewer serves no history ----

#[test]
fn f106_a_viewers_device_answers_no_history_request_and_nothing_waits_on_it() {
    let (server, a, b, g) = two_in_a_group();
    a.create(g, None, post("old"));
    a.sync();
    b.sync();
    a.sync();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    // The window passes: the rows are on the devices only.
    server.relay.advance(WINDOW_MS + 3_600_000);
    server.relay.evict();
    a.sync();
    b.sync();
    let a2 = Device::new(&server, 3, ANNA, NOON);
    a2.sync();
    assert_eq!(block_on(a.core.approve_pairing(block_on(a2.core.pairing_code()))).unwrap().len(), 1);
    a2.sync();
    assert_eq!(server.relay.open_requests(g), 1, "Anna's new phone asks for the history");

    // Bob's phone holds every row and the key, and would have answered. A
    // viewer's core does not try: nothing served, nothing failed, and the
    // request is still there.
    let report = b.sync();
    assert_eq!((report.history_served, report.failures.len()), (0, 0), "{report:?}");
    assert_eq!(server.relay.open_requests(g), 1);
    // A holder that writes answers it.
    assert_eq!(a.sync().history_served, 1);
    a2.sync();
    assert_eq!(block_on(a2.core.list_groups()).unwrap().iter().find(|v| v.id == g).map(|v| v.phase.clone()), Some("holder".to_owned()));
    assert_eq!(block_on(a2.core.list_objects(g)).len(), block_on(a.core.list_objects(g)).len());
}

#[test]
fn f106_a_new_device_does_not_wait_for_history_only_viewers_hold() {
    let (server, a, b, g) = two_in_a_group();
    a.create(g, None, post("old"));
    a.sync();
    b.sync();
    a.sync();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    server.relay.advance(WINDOW_MS + 3_600_000);
    server.relay.evict();
    a.sync();
    b.sync();
    // Anna's new phone is paired, and her old one is taken off the account
    // before it has served anything: the only other device that holds the
    // group is Bob's, a viewer's, from which the relay takes no answer.
    let a2 = Device::new(&server, 3, ANNA, NOON);
    a2.sync();
    block_on(a.core.approve_pairing(block_on(a2.core.pairing_code()))).unwrap();
    a2.sync();
    assert_eq!(block_on(a2.core.list_groups()).unwrap().iter().find(|v| v.id == g).map(|v| v.phase.clone()), Some("catching_up".to_owned()), "a device that may answer holds the group: it is waited for");
    block_on(a2.core.remove_device(device(&a))).unwrap();
    // The relay still counts Bob's phone a holder, so the request is open
    // and not `unfillable`. The new phone does not wait on it: it holds
    // the group from what the window had, and writes.
    let report = a2.sync();
    assert!(report.changed.contains(&g), "{report:?}");
    assert_eq!(block_on(a2.core.list_groups()).unwrap().iter().find(|v| v.id == g).map(|v| v.phase.clone()), Some("holder".to_owned()));
    let mine = a2.create(g, None, post("from the new phone"));
    a2.sync();
    assert!(block_on(a2.core.read_object(g, mine)).is_some_and(|o| !o.pending), "its write went");
    assert_eq!(b.sync().history_served, 0);
    b.sync();
    assert!(block_on(b.core.read_object(g, mine)).is_some());
}

// ---- F107: a generation that gave way on the server ----

#[test]
fn f107_a_generation_republished_after_its_publisher_left_is_taken_again() {
    let (server, a, b, g) = two_in_a_group();
    let c = Device::new(&server, 3, CARL, NOON);
    join(&a, &c, g);
    b.sync();
    a.sync();

    // Carl's phone publishes generation 2 and leaves Bob's phone out of it:
    // a wrap for Anna's only, as good as any (Carl holds generation 1).
    let first = GroupKey::from_bytes(c.storage.get(format!("k/{g}/1")).unwrap()[..32].try_into().unwrap());
    let carls = GroupKey::from_bytes([0xC4; 32]);
    let ids = WrapIds { group_id: g, key_id: 2, device_id: device(&a), wrapped_by_device: device(&c) };
    let wrapped = wrap(&carls, &[ANNA, BOB, CARL], &*c.key, &a.key.public_key(), ids, Shared::Chain { base_key_id: 1, key: &first }, &mut CoreRng::from_seed([0xC4; 32])).unwrap();
    block_on(server.devices.publish_wrapped_keys(device(&c), g, 2, vec![WrapFor { device_id: device(&a), wrapped }])).unwrap();
    assert_eq!(a.sync().keys_received, vec![g]);
    let under_carls = a.create(g, None, post("under the generation Carl published"));
    a.sync();
    assert_eq!(newest_key_id(&server, g), 2);

    // Carl is removed. Bob's phone, which never had generation 2, rotates:
    // the id is a gone publisher's, its batch leaves no holder out, so the
    // server lets the generation give way to Bob's.
    block_on(a.core.remove_member(g, CARL)).unwrap();
    assert_eq!(b.sync().keys_rotated, vec![g]);
    // Anna's phone holds a key under that id already. It takes the one
    // that replaced it: what it writes now is under the key Bob's phone
    // holds, and it mints nothing of its own.
    let report = a.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![]), "{report:?}");
    let after = a.create(g, None, post("after the generation gave way"));
    a.sync();
    b.sync();
    assert!(block_on(b.core.read_object(g, after)).is_some(), "both are on one key again");
    assert!(a.sync().keys_received.is_empty(), "taken once");
    // What Anna wrote under Carl's key she still reads, after a restart
    // too; Bob's phone, which Carl left out, never could.
    assert!(block_on(a.core.read_object(g, under_carls)).is_some());
    assert!(block_on(a.reopened(&server).read_object(g, under_carls)).is_some());
    assert!(block_on(b.core.read_object(g, under_carls)).is_none());
}

// ---- F108: a file the bucket already holds ----

fn put_in_bucket(server: &ModelServer, key: &str, bytes: Vec<u8>) {
    let request = crate::transport::Request { method: "PUT".into(), url: format!("https://app.example/bucket/{key}?size={}", bytes.len()), headers: Vec::new(), body: bytes };
    assert_eq!(block_on(crate::transport::Transport::send(server, request)).unwrap().status, 200);
}

#[test]
fn f108_an_upload_that_landed_unseen_is_uploaded_and_another_file_is_not_replaced() {
    let (server, a, b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    a.sync();
    let photo_with = |file: FileRef| ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(file), ..Default::default() });
    let empty = || ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() });

    // A file attached and sent, whose answer the phone never saw: the
    // bytes are in the bucket, and the phone still holds them to send.
    let photo = a.create(g, Some(album), empty());
    let file = block_on(a.core.attach_file(g, photo, "full".into(), vec![7; 500])).unwrap();
    a.edit(g, photo, photo_with(file.clone()));
    let key = blob_key(g, photo, "full");
    put_in_bucket(&server, &key, a.storage.get(format!("f/{g}/{photo}/full")).unwrap());
    // The storage service gives no second upload for the key. It is this
    // very file there, so it is uploaded, and the photo that names it goes.
    let report = a.sync();
    assert_eq!(report.files_uploaded, 1, "{report:?}");
    assert!(a.storage.keys("f/".to_owned()).is_empty());
    assert!(block_on(a.core.read_object(g, photo)).is_some_and(|o| !o.pending));
    b.sync();
    assert_eq!(block_on(b.core.download_file(g, photo, file)).unwrap(), vec![7; 500]);

    // Another file under the key is not this one and is never replaced:
    // the write that names this one is refused and told, not held until
    // the bucket forgets the other.
    let second = a.create(g, Some(album), empty());
    let waiting = block_on(a.core.attach_file(g, second, "full".into(), vec![8; 500])).unwrap();
    a.edit(g, second, photo_with(waiting));
    put_in_bucket(&server, &blob_key(g, second, "full"), vec![1; 540]);
    let report = a.sync();
    assert_eq!(report.files_uploaded, 0);
    assert!(matches!(&report.writes_refused[..], [RefusedWrite { object_id, .. }] if *object_id == second), "{report:?}");
    assert!(a.storage.keys("f/".to_owned()).is_empty() && block_on(a.core.read_object(g, second)).is_none());

    // The same for a file sent at once: a slot holds one file.
    let third = a.create(g, Some(album), empty());
    block_on(a.core.upload_file(g, third, "full".into(), vec![9; 100])).unwrap();
    assert!(matches!(block_on(a.core.upload_file(g, third, "full".into(), vec![9; 100])), Err(CoreError::Api { ref code, .. }) if code == "already_exists"));
}

// ---- The models' own rules, as the clients' tests rely on them ----

#[test]
fn a_relay_call_names_the_callers_own_device() {
    let (server, a, b, g) = two_in_a_group();
    a.create(g, None, post("one"));
    a.sync();
    b.sync();
    // Bob's session, Anna's device id: the relay refuses to ack, write,
    // ask or answer as a device that is not the caller's.
    let as_bob = |method: &str, body: Vec<u8>| -> u16 {
        let request = crate::transport::Request { method: "POST".into(), url: format!("https://app.example/api/relay.v1.RelayService/{method}"), headers: vec![crate::transport::Header::new("x-session-token", "tok-2")], body };
        block_on(crate::transport::Transport::send(&*server, request)).unwrap().status
    };
    use crate::schema::Message as _;
    let hers = device(&a).to_string();
    assert_eq!(as_bob("AckSeq", crate::proto::AckSeqRequest { device_id: hers.clone(), group_id: g.to_string(), seq: 0 }.encode()), 403);
    assert_eq!(as_bob("PushObjects", crate::proto::PushObjectsRequest { device_id: hers.clone(), group_id: g.to_string(), objects: vec![crate::proto::PushEntry { id: Uuid::from_u128(7).to_string(), value: vec![1], base_seq: 0, deleted: false }], quiet: false }.encode()), 403);
    assert_eq!(as_bob("RequestHistory", crate::proto::RequestHistoryRequest { device_id: hers.clone(), group_id: g.to_string(), from_seq: 1, to_seq: 1, object_id: String::new() }.encode()), 403);
    assert_eq!(as_bob("ClaimHistory", crate::proto::ClaimHistoryRequest { device_id: hers.clone(), request_id: Uuid::from_u128(1).to_string() }.encode()), 403);
    assert_eq!(as_bob("PushHistory", crate::proto::PushHistoryRequest { device_id: hers, request_id: Uuid::from_u128(1).to_string(), entries: Vec::new(), complete: true }.encode()), 403);
    assert_eq!(server.relay.ack(g, device(&a)), Some(server.relay.head(g).0), "her cursor is where she left it");
    // His own device goes on as before.
    assert_eq!(as_bob("AckSeq", crate::proto::AckSeqRequest { device_id: device(&b).to_string(), group_id: g.to_string(), seq: 0 }.encode()), 200);
}

#[test]
fn removing_a_member_revokes_the_groups_invites() {
    let (server, a, b, g) = two_in_a_group();
    let link = block_on(a.core.create_invite(g, "member".into(), 0, 0)).unwrap();
    a.sync();
    block_on(a.core.remove_member(g, BOB)).unwrap();
    // Bob kept the link. It admits nobody now, him least of all.
    assert!(matches!(block_on(b.core.join(link.clone())), Err(CoreError::Api { ref code, .. }) if code == "failed_precondition"));
    assert!(b.storage.keys("j/".to_owned()).is_empty(), "a join the server refused keeps no secret");
    let c = Device::new(&server, 3, CARL, NOON);
    assert!(matches!(block_on(c.core.join(link)), Err(CoreError::Api { ref code, .. }) if code == "failed_precondition"));
    // A link made after the removal works as ever.
    join(&a, &c, g);
}

#[test]
fn a_scan_of_a_code_without_a_secret_is_no_code() {
    let (server, a, _b, _g) = two_in_a_group();
    let a2 = Device::new(&server, 3, ANNA, NOON);
    a2.sync();
    let code = block_on(a2.core.pairing_code());
    let before = code.rsplit_once('/').unwrap().0.to_owned();
    assert_eq!(block_on(a.core.approve_pairing(before)), Err(PairingError::NotACode));
}
