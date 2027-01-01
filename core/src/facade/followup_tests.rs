//! What the shells hit while building every screen, through the whole
//! facade: devices over the in-memory server, nothing mocked
//! (`docs/01-deappje/03-testing.md`, F18, F19, F36-F38, F44).

use uuid::Uuid;

use super::derived_tests::{ANNA, BOB, CARL, Device, NOON, api_code, tap, two_in_a_group};
use super::*;
use crate::harness::{ModelServer, ServerPart, block_on};
use crate::kratos::Identity;
use crate::relay::Relay as _;
use crate::shell::Secrets as _;

fn post(text: &str) -> ObjectBody {
    ObjectBody::Post(Post { text: text.into() })
}

fn pending(device: &Device, g: Uuid) -> Vec<Uuid> {
    block_on(device.core.list_objects(g)).into_iter().filter(|o| o.pending).map(|o| o.id).collect()
}

// ---- F18: parts of the server down, and no network at all ----

#[test]
fn f18_each_part_of_the_server_can_be_down_by_itself() {
    let (server, a, _b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let photo = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    let file = block_on(a.core.upload_file(g, photo, "full".into(), vec![7; 100])).unwrap();
    a.sync();
    let other = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    let unavailable = |result: Result<(), CoreError>| assert_eq!(api_code(result), "unavailable");

    // Presigning down: no upload, no download; the rest goes on.
    server.set_outage_of(ServerPart::Storage, true);
    unavailable(block_on(a.core.upload_file(g, other, "full".into(), vec![1; 10])).map(|_| ()));
    unavailable(block_on(a.core.download_file(g, photo, file.clone())).map(|_| ()));
    assert!(!server.bucket_has(&blob_key(g, other, "full")));
    a.sync();
    server.set_outage_of(ServerPart::Storage, false);

    // The bucket down: the presign answers, the bytes do not move, and a
    // file that is there is not told gone.
    server.set_outage_of(ServerPart::Bucket, true);
    unavailable(block_on(a.core.upload_file(g, other, "full".into(), vec![1; 10])).map(|_| ()));
    unavailable(block_on(a.core.download_file(g, photo, file.clone())).map(|_| ()));
    assert!(!server.bucket_has(&blob_key(g, other, "full")));
    server.set_outage_of(ServerPart::Bucket, false);
    assert_eq!(block_on(a.core.download_file(g, photo, file.clone())).unwrap(), vec![7; 100]);
    assert_eq!(api_code(block_on(a.core.download_file(g, other, FileRef { slot: "full".into(), ..Default::default() }))), "not_found", "a file that was never there");

    // The group service down: the lists fail and so does a sync, which
    // starts with the groups; what the device holds is still read.
    server.set_outage_of(ServerPart::Group, true);
    unavailable(block_on(a.core.list_groups()).map(|_| ()));
    unavailable(block_on(a.core.list_members(g)).map(|_| ()));
    unavailable(block_on(a.core.sync()).map(|_| ()));
    assert!(block_on(a.core.read_object(g, photo)).is_some());
    server.set_outage_of(ServerPart::Group, false);

    // The device service down stops a sync at the keys; the relay down
    // fails each group's sync and says so per group.
    server.set_outage_of(ServerPart::Device, true);
    unavailable(block_on(a.core.sync()).map(|_| ()));
    server.set_outage_of(ServerPart::Device, false);
    server.set_outage_of(ServerPart::Relay, true);
    let report = block_on(a.core.sync()).unwrap();
    assert!(!report.failed.is_empty() && report.failed.iter().all(|f| f.contains("Unavailable")), "{report:?}");
    // The same failures, typed: an outage, for the group, one per line.
    assert_eq!(report.failures.len(), report.failed.len(), "{report:?}");
    assert!(report.failures.iter().all(|f| f.group_id == Some(g) && f.kind == SyncFailureKind::Unreachable), "{report:?}");
    server.set_outage_of(ServerPart::Relay, false);

    // Kratos down: the session cannot be asked about; it is not ended, and
    // nobody answering is not a failed login.
    server.set_outage_of(ServerPart::Kratos, true);
    assert_eq!(api_code(block_on(a.core.restore_session())), "unavailable");
    assert_eq!(api_code(block_on(a.core.start_login("deappje://auth".into()))), "unavailable");
    server.set_outage_of(ServerPart::Kratos, false);
    assert!(block_on(a.core.restore_session()).unwrap().is_some());

    // No network at all: nothing answers, and everything is back after.
    let late = a.create(g, None, post("written in a tunnel"));
    server.set_offline(true);
    unavailable(block_on(a.core.sync()).map(|_| ()));
    unavailable(block_on(a.core.list_groups()).map(|_| ()));
    unavailable(block_on(a.core.upload_file(g, other, "full".into(), vec![1; 10])).map(|_| ()));
    unavailable(block_on(a.core.download_file(g, photo, file.clone())).map(|_| ()));
    assert!(block_on(a.core.restore_session()).is_err());
    assert_eq!(pending(&a, g), vec![late], "the outbox keeps the write");
    server.set_offline(false);
    let report = a.sync();
    assert!(report.changed.contains(&g) && pending(&a, g).is_empty());

    // `set_outage` means what it did: the relay and the device service.
    server.set_outage(true);
    unavailable(block_on(a.core.sync()).map(|_| ()));
    assert!(block_on(a.core.list_groups()).is_ok() && block_on(a.core.list_members(g)).is_ok());
    assert_eq!(block_on(a.core.download_file(g, photo, file)).unwrap(), vec![7; 100]);
    server.set_outage(false);
    a.sync();
}

// ---- F19: what the device knows without the server ----

fn roles(known: &KnownGroups) -> Vec<(Uuid, Option<Uuid>, bool, &str, &str)> {
    known.groups.iter().map(|g| (g.id, g.parent_group_id, g.holds_keys, g.phase.as_str(), g.role.as_str())).collect()
}

fn role_of(known: &KnownMembers, user: Uuid) -> &str {
    known.members.iter().find(|m| m.user_id == user).map_or("", |m| m.role.as_str())
}

#[test]
fn f19_the_groups_and_members_as_last_heard_when_the_server_cannot_be_reached() {
    let (server, a, b, g) = two_in_a_group();
    let sub = block_on(a.core.create_group(Some(g))).unwrap();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();

    // Online the answers are the server's, and say so.
    let known = block_on(b.core.known_groups()).unwrap();
    assert!(known.fresh);
    assert_eq!(roles(&known), vec![(g, None, true, "holder", "viewer")]);
    assert_eq!(known.groups, block_on(b.core.list_groups()).unwrap());
    let members = block_on(b.core.known_members(g)).unwrap();
    assert!(members.fresh);
    assert_eq!(members.members, block_on(b.core.list_members(g)).unwrap());
    assert_eq!(members.members.len(), 2);
    assert_eq!((role_of(&members, ANNA), role_of(&members, BOB)), ("admin", "viewer"));
    assert_eq!(roles(&block_on(a.core.known_groups()).unwrap()), vec![(g, None, true, "holder", "admin"), (sub, Some(g), true, "new", "admin")]);

    // Without a network the same answers, said not fresh; the calls that
    // only ask the server fail as they did.
    server.set_offline(true);
    let offline = block_on(b.core.known_groups()).unwrap();
    assert!(!offline.fresh);
    assert_eq!(offline.groups, known.groups);
    assert_eq!(api_code(block_on(b.core.list_groups())), "unavailable");
    let offline = block_on(b.core.known_members(g)).unwrap();
    assert!(!offline.fresh);
    assert_eq!(offline.members, members.members);
    assert_eq!(api_code(block_on(b.core.list_members(g))), "unavailable");
    assert!(matches!(block_on(b.core.create_object(g, None, post("no"))), Err(CoreError::Forbidden { .. })), "a viewer, with or without a network");
    let heard = block_on(a.core.known_groups()).unwrap();
    let mut heard = roles(&heard);
    heard.sort();
    let mut expected = vec![(g, None, true, "holder", "admin"), (sub, Some(g), true, "new", "admin")];
    expected.sort();
    assert_eq!(heard, expected, "a subgroup with its parent");
    // A group whose members this device never listed: the failure stands.
    assert_eq!(api_code(block_on(a.core.known_members(sub))), "unavailable");

    // After a restart without a network the device still knows.
    let restarted = Device::open(&server, b.seed, &b.storage, &b.secrets, &b.key, &b.clock);
    let again = block_on(restarted.known_groups()).unwrap();
    assert!(!again.fresh);
    assert_eq!(again.groups, known.groups);
    assert_eq!(block_on(restarted.known_members(g)).unwrap().members, members.members);
    drop(restarted);

    // The group service alone down is the same; back, the answer is fresh
    // and what changed meanwhile is heard.
    server.set_offline(false);
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    server.set_outage_of(ServerPart::Group, true);
    assert_eq!(roles(&block_on(b.core.known_groups()).unwrap()), vec![(g, None, true, "holder", "viewer")], "as last heard");
    server.set_outage_of(ServerPart::Group, false);
    let known = block_on(b.core.known_groups()).unwrap();
    assert!(known.fresh);
    assert_eq!(roles(&known), vec![(g, None, true, "holder", "member")]);
    assert_eq!(role_of(&block_on(b.core.known_members(g)).unwrap(), BOB), "member");
    server.set_offline(true);
    assert_eq!(roles(&block_on(b.core.known_groups()).unwrap()), vec![(g, None, true, "holder", "member")]);
    assert_eq!(role_of(&block_on(b.core.known_members(g)).unwrap(), BOB), "member");
    server.set_offline(false);

    // A refusal is an answer: what the device remembers does not stand in
    // for it, and a group that is not the user's any more is not listed
    // from memory either.
    block_on(a.core.remove_member(g, BOB)).unwrap();
    assert_eq!(api_code(block_on(b.core.known_members(g))), "permission_denied");
    assert!(block_on(b.core.known_groups()).unwrap().groups.is_empty());
    server.set_offline(true);
    let gone = block_on(b.core.known_groups()).unwrap();
    assert!(!gone.fresh && gone.groups.is_empty());
    assert_eq!(api_code(block_on(b.core.known_members(g))), "unavailable");
    server.set_offline(false);
    assert!(b.storage.keys("r/".to_owned()).is_empty() && b.storage.keys("m/".to_owned()).is_empty());

    // Leaving a group forgets what was heard of it.
    block_on(a.core.known_members(sub)).unwrap();
    block_on(a.core.list_members(g)).unwrap();
    assert_eq!(a.storage.keys("m/".to_owned()).len(), 2);
    block_on(a.core.delete_group(sub)).unwrap();
    assert_eq!(a.storage.keys("r/".to_owned()), vec![format!("r/{g}")]);
    assert_eq!(a.storage.keys("m/".to_owned()), vec![format!("m/{g}")]);

    // An account deleted, or a browser that takes itself out, keeps
    // nothing it heard either: not of a group it holds, not of one it was
    // only listed in (Carl joined and holds no key yet).
    let c = Device::new(&server, 3, CARL, NOON);
    let link = block_on(a.core.create_invite(g, "member".into(), 0, 0)).unwrap();
    block_on(c.core.join(link)).unwrap();
    assert_eq!(block_on(c.core.known_groups()).unwrap().groups.len(), 1);
    block_on(c.core.known_members(g)).unwrap();
    assert!(!c.storage.keys("r/".to_owned()).is_empty() && !c.storage.keys("m/".to_owned()).is_empty());
    block_on(c.core.remove_device(block_on(c.core.device_id()))).unwrap();
    a.sync();
    block_on(a.core.delete_account()).unwrap();
    for device in [&a, &c] {
        for prefix in ["g/", "k/", "t/", "u/", "r/", "m/", "w/", "q/", "f/"] {
            assert_eq!(device.storage.keys(prefix.to_owned()), Vec::<String>::new(), "{prefix}");
        }
    }
    assert!(a.secrets.get_secret(SECRET_IDENTITY.to_owned()).is_none());
}

// ---- F51: subgroup trust is parent trust ----

fn holds(device: &Device, group: Uuid) -> bool {
    block_on(device.core.list_groups()).unwrap().iter().any(|v| v.id == group && v.holds_keys)
}

#[test]
fn f51_a_subgroups_keys_go_out_under_the_parents_key() {
    let (server, a, b, g) = two_in_a_group();
    let sub = block_on(a.core.create_group(Some(g))).unwrap();
    let profile = a.create(sub, None, ObjectBody::GroupProfile(GroupProfile { name: "Side".into(), ..Default::default() }));
    a.sync();
    let device = |d: &Device| block_on(d.core.device_id());
    let requests_of = |holder: &Device, asking: &Device| -> Vec<PendingRequestView> { block_on(holder.core.pending_key_requests()).unwrap().into_iter().filter(|r| r.device_id == device(asking)).collect() };

    // Anna made the subgroup on this phone: adding Bob publishes its key
    // for his phone, which holds the parent's, at once, sealed under the
    // parent's key. Nobody asks, nobody approves.
    block_on(a.core.add_member(sub, BOB, "member".into())).unwrap();
    assert!(server.devices.holders(sub).contains(&device(&b)));
    assert_eq!(server.devices.open_requests(sub), 0);
    for wrap in server.devices.wraps_for(device(&b)).iter().filter(|k| k.group_id == sub) {
        assert!(matches!(crate::keyring::WrapForm::of(&wrap.wrapped), Some(crate::keyring::WrapForm::Bound(crate::keyring::Binding::Parent { group_id, key_id: 1 })) if group_id == g));
    }
    assert_eq!(b.sync().keys_received, vec![sub]);
    b.sync();
    assert!(block_on(b.core.read_object(sub, profile)).is_some());
    assert!(block_on(a.core.pending_key_requests()).unwrap().is_empty());

    // Bob's second phone joins the parent later, so it was no holder when
    // he was added: it asks for the keys of both. A request is answered by
    // a person, never by a sync on the server's word that the device holds
    // the parent's key (it holds none).
    let b2 = Device::new(&server, 3, BOB, NOON);
    b2.sync();
    a.sync();
    b.sync();
    assert_eq!((server.devices.open_requests(g), server.devices.open_requests(sub)), (1, 1), "no sync answers a request");
    let mine = requests_of(&b, &b2);
    assert_eq!(mine.len(), 2, "{mine:?}");
    let (of_parent, of_sub) = (mine.iter().find(|r| r.group_id == g).unwrap(), mine.iter().find(|r| r.group_id == sub).unwrap());
    // The parent's request has nothing a tap could bind its keys to: that
    // phone is paired. The subgroup's has the parent's key.
    assert_eq!((of_parent.needs_pairing, of_sub.needs_pairing), (true, false));
    assert_eq!(tap(&b, of_parent), Err(ApprovalError::NeedsPairing { device_id: device(&b2) }));
    tap(&b, of_sub).unwrap();
    assert_eq!(server.devices.open_requests(sub), 0);
    // Approved, and still closed to it: the subgroup's key is sealed under
    // the parent's, which that phone does not hold yet. It waits, and its
    // sync says so.
    let report = block_on(b2.core.sync()).unwrap();
    assert!(report.keys_received.is_empty(), "{report:?}");
    assert_eq!(report.failures, vec![SyncFailure { group_id: Some(sub), kind: SyncFailureKind::NoKey }]);
    assert!(!holds(&b2, sub));
    assert_eq!(block_on(b.core.approve_pairing(block_on(b2.core.pairing_code()))).unwrap().len(), 1);
    let received = b2.sync().keys_received;
    assert!(received.contains(&g) && received.contains(&sub), "the parent's key, and with it the subgroup's: {received:?}");
    assert!(holds(&b2, sub));

    // Carl joins the parent and Bob adds him to the subgroup. Bob's phone
    // did not mint the subgroup's key, so nothing is published; Carl's
    // phone asks, and a holder's person approves it with a tap.
    let c = Device::new(&server, 4, CARL, NOON);
    super::derived_tests::join(&a, &c, g);
    block_on(b.core.add_member(sub, CARL, "member".into())).unwrap();
    assert!(!server.devices.holders(sub).contains(&device(&c)));
    c.sync();
    a.sync();
    assert_eq!(server.devices.open_requests(sub), 1);
    let waiting = requests_of(&a, &c);
    assert_eq!(waiting.iter().map(|r| (r.group_id, r.needs_pairing)).collect::<Vec<_>>(), vec![(sub, false)]);
    assert_eq!(server.devices.open_requests(sub), 1, "listing answers nothing");
    tap(&a, &waiting[0]).unwrap();
    assert_eq!(c.sync().keys_received, vec![sub]);

    // A viewer of the subgroup answers nobody else's device: the server
    // refuses it, and the request waits for a holder that may.
    block_on(a.core.set_member_role(sub, BOB, "viewer".into())).unwrap();
    let c2 = Device::new(&server, 5, CARL, NOON);
    c2.sync();
    let asked = requests_of(&b, &c2);
    let of_sub = asked.iter().find(|r| r.group_id == sub).unwrap();
    assert!(matches!(tap(&b, of_sub), Err(ApprovalError::Failed { ref kind, code: Some(ref code), .. }) if kind == "api" && code == "permission_denied"));
    assert_eq!(server.devices.open_requests(sub), 1);
    super::derived_tests::pair(&c, &c2);
    assert!(holds(&c2, g) && holds(&c2, sub), "Carl's own phone pairs it into both");

    // With a second generation the keys cannot be published in one call,
    // so nothing is: no device is left with half of them. The device
    // asks, a holder's person approves, every generation goes out under
    // the parent's key, and it reads what was written under each.
    block_on(a.core.remove_member(sub, CARL)).unwrap();
    block_on(a.core.rotate_keys(sub)).unwrap();
    let later = a.create(sub, None, post("under the second key"));
    a.sync();
    block_on(a.core.add_member(sub, CARL, "member".into())).unwrap();
    assert!(!server.devices.holders(sub).contains(&device(&c)));
    c.sync();
    let waiting = requests_of(&a, &c);
    assert_eq!(waiting.len(), 1, "{waiting:?}");
    tap(&a, &waiting[0]).unwrap();
    c.sync();
    c.sync();
    assert!(block_on(c.core.read_object(sub, profile)).is_some() && block_on(c.core.read_object(sub, later)).is_some());
}

// ---- F52: starting without a network ----

#[test]
fn f52_an_app_started_without_a_network_opens_on_what_the_device_holds() {
    let (server, a, b, g) = two_in_a_group();
    let before = a.create(g, None, post("before"));
    a.sync();
    b.sync();
    let token = b.secrets.get_secret(SECRET_SESSION_TOKEN.to_owned()).unwrap();
    let bob = Identity { id: BOB.to_string(), email: Some(format!("{BOB}@example")) };

    // Online the answer is the server's.
    assert_eq!(block_on(b.core.known_session()).unwrap(), Some(KnownSession { identity: bob.clone(), fresh: true }));

    // The phone is started without a network: the server cannot say who
    // the session is, the core says who it last was, and the app opens on
    // what the device holds.
    server.set_offline(true);
    let offline = Device::open(&server, b.seed, &b.storage, &b.secrets, &b.key, &b.clock);
    assert_eq!(block_on(offline.user_id()), None);
    assert_eq!(api_code(block_on(offline.restore_session())), "unavailable", "as it was: the server is asked and cannot be, which is no failed login");
    assert_eq!(block_on(offline.known_session()).unwrap(), Some(KnownSession { identity: bob.clone(), fresh: false }));
    assert_eq!(block_on(offline.user_id()), Some(BOB));
    let known = block_on(offline.known_groups()).unwrap();
    assert_eq!((known.fresh, known.groups.len(), known.groups[0].role.as_str()), (false, 1, "member"));
    assert!(block_on(offline.read_object(g, before)).is_some());
    let written = block_on(offline.create_object(g, None, post("written in a tunnel"))).unwrap();
    assert!(block_on(offline.read_object(g, written)).unwrap().pending);
    assert_eq!(api_code(block_on(offline.sync())), "unavailable");

    // The network is back: the same call is fresh, and the write goes.
    server.set_offline(false);
    assert_eq!(block_on(offline.known_session()).unwrap(), Some(KnownSession { identity: bob.clone(), fresh: true }));
    assert!(block_on(offline.sync()).unwrap().failed.is_empty());
    assert!(!block_on(offline.read_object(g, written)).unwrap().pending);

    // Kratos alone failing is the same; it has not said the session is
    // over.
    server.set_outage_of(ServerPart::Kratos, true);
    assert_eq!(block_on(offline.known_session()).unwrap(), Some(KnownSession { identity: bob.clone(), fresh: false }));
    server.set_outage_of(ServerPart::Kratos, false);

    // A server that answers "not signed in" signs the device out, and
    // nobody is remembered after that, with or without a network.
    server.sign_out(token.clone());
    assert_eq!(block_on(offline.known_session()).unwrap(), None);
    assert_eq!(block_on(offline.user_id()), None);
    assert!(b.secrets.get_secret(SECRET_SESSION_TOKEN.to_owned()).is_none() && b.secrets.get_secret(SECRET_IDENTITY.to_owned()).is_none());
    server.set_offline(true);
    assert_eq!(block_on(offline.known_session()).unwrap(), None);
    assert!(matches!(block_on(offline.create_object(g, None, post("nobody's"))), Err(CoreError::NotSignedIn)));
    server.set_offline(false);

    // Another session is another person until the server says who: a
    // token the server never answered for is nobody offline. Signing out
    // forgets too.
    server.session("tok-new", BOB);
    block_on(offline.set_session_token(Some("tok-new".into())));
    server.set_offline(true);
    assert_eq!(api_code(block_on(offline.known_session())), "unavailable", "never heard who this session is");
    server.set_offline(false);
    assert!(block_on(offline.restore_session()).unwrap().is_some());
    server.set_offline(true);
    assert_eq!(block_on(offline.known_session()).unwrap().map(|k| k.fresh), Some(false), "restore_session keeps it too");
    block_on(offline.logout()).unwrap();
    assert_eq!(block_on(offline.known_session()).unwrap(), None);
    server.set_offline(false);
    assert_eq!(block_on(a.core.known_session()).unwrap().map(|k| k.identity.id), Some(ANNA.to_string()));
}

// ---- F53: the rotation after a member is gone ----

/// The key generation the group's newest row on the server is sealed
/// under.
fn newest_key_id(server: &ModelServer, g: Uuid) -> u32 {
    let log = server.relay.log(g);
    let newest = log.iter().rev().find_map(|e| e.value.as_ref()).expect("a live row");
    crate::envelope::Envelope::peek(newest).unwrap().key_id
}

#[test]
fn f53_a_sync_mints_the_next_key_when_a_member_is_gone() {
    let (server, a, b, g) = two_in_a_group();
    let c = Device::new(&server, 3, CARL, NOON);
    super::derived_tests::join(&a, &c, g);
    b.sync();
    let device = |d: &Device| block_on(d.core.device_id());
    a.create(g, None, post("while Carl is here"));
    assert!(a.sync().keys_rotated.is_empty(), "a joiner brings no rotation");
    assert_eq!(newest_key_id(&server, g), 1);

    // Carl leaves by himself: no admin's screen rotates. The next holder
    // to sync does, once, and what it writes from then on is under the
    // new key (a write that was waiting in the outbox was sealed when it
    // was made, and goes as it is).
    block_on(c.core.leave_group(g)).unwrap();
    let report = a.sync();
    assert_eq!(report.keys_rotated, vec![g], "{report:?}");
    assert!(!server.devices.holders(g).contains(&device(&c)));
    a.create(g, None, post("after Carl"));
    assert!(a.sync().keys_rotated.is_empty());
    assert_eq!(newest_key_id(&server, g), 2);

    // The other holder receives the generation and mints none.
    let report = b.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![]), "{report:?}");
    b.sync();
    assert_eq!(block_on(b.core.list_objects(g)).len(), block_on(a.core.list_objects(g)).len());
    b.create(g, None, post("Bob, under the new key"));
    b.sync();
    assert_eq!(newest_key_id(&server, g), 2);

    // Whoever syncs first after the next departure mints; the other does
    // not mint a second.
    let d = Device::new(&server, 4, Uuid::from_u128(0xD0), NOON);
    super::derived_tests::join(&a, &d, g);
    b.sync();
    block_on(d.core.leave_group(g)).unwrap();
    assert_eq!(b.sync().keys_rotated, vec![g]);
    let report = a.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![]), "{report:?}");
    a.create(g, None, post("under the third"));
    a.sync();
    assert_eq!(newest_key_id(&server, g), 3);

    // An admin's removal followed by the screen's `rotate_keys` is one
    // rotation, not two. A member taking one of their own devices off the
    // account brings one as well: the device that went still has every
    // key it held, and it may be one that was lost. The holder that saw
    // it hold the key mints, at its next sync; the other receives.
    let e = Device::new(&server, 5, Uuid::from_u128(0xE0), NOON);
    super::derived_tests::join(&a, &e, g);
    b.sync();
    block_on(a.core.remove_member(g, e.user)).unwrap();
    block_on(a.core.rotate_keys(g)).unwrap();
    assert!(a.sync().keys_rotated.is_empty());
    let report = b.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![]), "{report:?}");
    let b2 = Device::new(&server, 6, BOB, NOON);
    super::derived_tests::pair(&b, &b2);
    assert_eq!(block_on(b.core.remove_device(device(&b2))).unwrap(), vec![g]);
    assert!(server.devices.take_wakeups(device(&a)).contains(&crate::harness::DeviceWakeup::Rotate { group_id: g }), "the remaining holders are told");
    assert_eq!(b.sync().keys_rotated, vec![g]);
    let report = a.sync();
    assert_eq!((report.keys_received.clone(), report.keys_rotated.clone()), (vec![g], vec![]), "{report:?}");
    assert!(b.sync().keys_rotated.is_empty(), "once");

    // The device keeps who was here under the latest key across restarts.
    let f = Device::new(&server, 7, Uuid::from_u128(0xF0), NOON);
    super::derived_tests::join(&a, &f, g);
    block_on(f.core.leave_group(g)).unwrap();
    let reopened = a.reopened(&server);
    assert_eq!(block_on(reopened.sync()).unwrap().keys_rotated, vec![g]);
}

// ---- F36: who may put a file into the bucket ----

#[test]
fn f36_a_viewers_upload_is_refused_before_anything_is_sent() {
    let (server, a, b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let photo = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    a.sync();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    let key = blob_key(g, photo, "full");

    // A viewer's upload is refused like every write of theirs, and
    // nothing reaches the bucket.
    assert!(matches!(block_on(b.core.upload_file(g, photo, "full".into(), vec![7; 100])), Err(CoreError::Forbidden { .. })));
    assert!(!server.bucket_has(&key));

    // A member's lands; the viewer reads it.
    let file = block_on(a.core.upload_file(g, photo, "full".into(), vec![7; 100])).unwrap();
    assert!(server.bucket_has(&key));
    a.edit(g, photo, ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(file.clone()), ..Default::default() }));
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.download_file(g, photo, file)).unwrap(), vec![7; 100]);

    // Promoted, the same upload goes.
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    b.sync();
    block_on(b.core.upload_file(g, photo, "file".into(), vec![8; 10])).unwrap();
    assert!(server.bucket_has(&blob_key(g, photo, "file")));

    // What the storage service refuses, the model refuses the same: a
    // slot it does not know, a file over the slot's cap, a stranger.
    assert_eq!(api_code(block_on(a.core.upload_file(g, photo, "thumb".into(), vec![1]))), "invalid_argument");
    assert_eq!(api_code(block_on(a.core.upload_file(g, photo, "FULL".into(), vec![1]))), "invalid_argument");
    let over = vec![0; crate::harness::SLOT_MAX_BYTES as usize - 39];
    assert_eq!(api_code(block_on(a.core.upload_file(g, photo, "full".into(), over))), "invalid_argument", "one byte over the cap once sealed");
    let c = Device::new(&server, 3, CARL, NOON);
    assert_eq!(api_code(block_on(c.core.upload_file(g, photo, "full".into(), vec![1]))), "permission_denied");
    assert_eq!(api_code(block_on(c.core.download_file(g, photo, FileRef { slot: "full".into(), ..Default::default() }))), "permission_denied");
}

#[test]
fn f36_a_files_name_and_media_type_travel_in_its_reference() {
    let (server, a, b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let photo = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    let mut file = block_on(a.core.upload_file(g, photo, "full".into(), vec![7; 100])).unwrap();
    assert_eq!((file.name.as_str(), file.media_type.as_str()), ("", ""), "the shell names it");
    file.name = "IMG_0042.jpg".into();
    file.media_type = "image/jpeg".into();
    a.edit(g, photo, ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(file.clone()), ..Default::default() }));
    a.sync();
    b.sync();
    let ObjectBody::Photo(seen) = block_on(b.core.read_object(g, photo)).unwrap().body else { panic!("a photo") };
    assert_eq!(seen.full, Some(file.clone()));
    assert_eq!(block_on(b.core.download_file(g, photo, seen.full.unwrap())).unwrap(), vec![7; 100]);
    // The type that gained the fields says so in its header: a core that
    // does not know them does not rewrite the object.
    let row = server.relay.log(g).into_iter().find(|e| e.id == photo).unwrap();
    assert_eq!(crate::envelope::Envelope::peek(row.value.as_ref().unwrap()).unwrap().schema_version, 2);

    // A reference written without them reads with both empty, and a name
    // that is a path or a media type that is not text is refused.
    let old = FileRef { name: String::new(), media_type: String::new(), ..file.clone() };
    let mut fields = crate::schema::Message::to_fields(&old);
    assert_eq!(fields.len(), 4, "empty fields are absent on the wire");
    assert_eq!(<FileRef as crate::schema::Message>::from_fields(&fields).unwrap(), old);
    fields.truncate(4);
    for (name, media_type) in [("../etc/passwd", "image/jpeg"), ("a\\b.jpg", "image/jpeg"), ("ok.jpg", "image/jp\u{e9}g"), ("line\nbreak.jpg", "")] {
        let bad = FileRef { name: name.into(), media_type: media_type.into(), ..file.clone() };
        assert!(matches!(block_on(a.core.edit_object(g, photo, ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(bad), ..Default::default() }))), Err(CoreError::Invalid { .. })), "{name} {media_type}");
    }
}

// ---- F39: one section's objects ----

fn ids_of(views: Vec<ObjectView>) -> Vec<Uuid> {
    views.into_iter().map(|v| v.id).collect()
}

fn sorted(mut ids: Vec<Uuid>) -> Vec<Uuid> {
    ids.sort();
    ids
}

#[test]
fn f39_a_section_lists_its_objects_by_type_and_by_parent() {
    let (_server, a, b, g) = two_in_a_group();
    let (first, second) = (a.create(g, None, post("first")), a.create(g, None, post("second")));
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let picture = || ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() });
    let (in_album, also_in_album, under_post) = (a.create(g, Some(album), picture()), a.create(g, Some(album), picture()), a.create(g, Some(first), picture()));
    let comment = a.create(g, Some(first), ObjectBody::Comment(Comment { text: "nice".into() }));
    a.sync();
    b.sync();
    let of = |d: &Device, types: &[&str], parent: Option<Uuid>| ids_of(block_on(d.core.list_objects_of(g, types.iter().map(|t| (*t).to_owned()).collect(), parent)).unwrap());

    for device in [&a, &b] {
        assert_eq!(of(device, &["Post"], None), sorted(vec![first, second]));
        assert_eq!(of(device, &["Post", "Album"], None), sorted(vec![first, second, album]));
        assert_eq!(of(device, &["Photo"], None), sorted(vec![in_album, also_in_album, under_post]));
        assert_eq!(of(device, &["Photo"], Some(album)), sorted(vec![in_album, also_in_album]));
        assert_eq!(of(device, &[], Some(first)), sorted(vec![under_post, comment]), "every type under a parent");
        assert_eq!(of(device, &["Comment"], Some(album)), Vec::<Uuid>::new());
        assert_eq!(of(device, &[], None), ids_of(block_on(device.core.list_objects(g))), "nothing named is the whole group");
        assert_eq!(block_on(device.core.list_objects_of(g, vec!["Post".into()], None)).unwrap(), block_on(device.core.list_objects(g)).into_iter().filter(|v| matches!(v.body, ObjectBody::Post(_))).collect::<Vec<_>>(), "the same views");
    }

    // A write that waits in the outbox is listed, pending; a deleted
    // object is not, nor what went with it.
    let waiting = b.create(g, None, post("waiting"));
    assert!(block_on(b.core.list_objects_of(g, vec!["Post".into()], None)).unwrap().iter().any(|v| v.id == waiting && v.pending));
    block_on(b.core.delete_object(g, first)).unwrap();
    assert_eq!(of(&b, &["Post"], None), sorted(vec![second, waiting]));
    assert_eq!(of(&b, &[], Some(first)), Vec::<Uuid>::new());

    // A name that is no type, and a group the device does not hold.
    assert!(matches!(block_on(a.core.list_objects_of(g, vec!["post".into()], None)), Err(CoreError::Invalid { .. })));
    assert!(block_on(a.core.list_objects_of(Uuid::from_u128(404), vec!["Post".into()], None)).unwrap().is_empty());
}

// ---- F54: the general pool ----

#[test]
fn f54_the_general_pool_is_made_once_with_the_title_every_shell_gives_it() {
    let (_server, a, b, g) = two_in_a_group();
    let pool = a.core.general_pool_id(g);
    let title = |d: &Device| match block_on(d.core.read_object(g, pool)).map(|v| v.body) {
        Some(ObjectBody::ExpensePool(p)) => Some(p.title),
        _ => None,
    };
    assert_eq!(title(&a), None);

    // Both phones need it before they have synced: each makes it, and
    // there is one.
    assert_eq!(block_on(a.core.ensure_general_pool(g)).unwrap(), pool);
    assert_eq!(block_on(b.core.ensure_general_pool(g)).unwrap(), pool);
    assert_eq!((title(&a).as_deref(), title(&b).as_deref()), (Some("General"), Some("General")));
    assert_eq!(GENERAL_POOL_TITLE, "General");
    for device in [&a, &b, &a, &b] {
        let report = device.sync();
        assert!(report.invalid.is_empty() && report.writes_refused.is_empty() && report.edits_dropped.is_empty(), "{report:?}");
    }
    for device in [&a, &b] {
        assert_eq!(block_on(device.core.list_objects_of(g, vec!["ExpensePool".into()], None)).unwrap().len(), 1);
        assert!(pending(device, g).is_empty());
    }

    // One that is there is left as it is, renamed or not, and nothing is
    // written.
    assert_eq!(block_on(a.core.ensure_general_pool(g)).unwrap(), pool);
    assert!(pending(&a, g).is_empty());
    a.edit(g, pool, ObjectBody::ExpensePool(ExpensePool { title: "Kitty".into(), archived: false }));
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.ensure_general_pool(g)).unwrap(), pool);
    assert_eq!(title(&b).as_deref(), Some("Kitty"));
    assert!(pending(&b, g).is_empty());

    // Making it is a write: a viewer gets the id of one that exists, and
    // is refused where there is none.
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    assert_eq!(block_on(b.core.ensure_general_pool(g)).unwrap(), pool);
    let (_server, a2, b2, g2) = two_in_a_group();
    block_on(a2.core.set_member_role(g2, BOB, "viewer".into())).unwrap();
    b2.sync();
    assert!(matches!(block_on(b2.core.ensure_general_pool(g2)), Err(CoreError::Forbidden { .. })));
    assert!(pending(&b2, g2).is_empty());
}

// ---- F55: a file attached without a network ----

#[test]
fn f55_a_file_attached_offline_waits_for_the_bucket_and_holds_its_write_back() {
    let (server, a, b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    a.sync();
    b.sync();
    let photo_with = |file: FileRef| ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(file), ..Default::default() });
    let empty = || ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() });
    let on_server = |id: Uuid| server.relay.log(g).iter().any(|e| e.id == id);

    // Without a network `upload_file` cannot work; `attach_file` seals the
    // file, answers its reference and keeps the bytes. The device shows
    // its own picture from there, also after a restart.
    server.set_offline(true);
    let photo = a.create(g, Some(album), empty());
    assert_eq!(api_code(block_on(a.core.upload_file(g, photo, "full".into(), vec![7; 500]))), "unavailable");
    let file = block_on(a.core.attach_file(g, photo, "full".into(), vec![7; 500])).unwrap();
    a.edit(g, photo, photo_with(file.clone()));
    assert_eq!(block_on(a.core.download_file(g, photo, file.clone())).unwrap(), vec![7; 500]);
    assert_eq!(a.storage.keys("f/".to_owned()), vec![format!("f/{g}/{photo}/full")]);
    assert_eq!(api_code(block_on(a.core.sync())), "unavailable");
    let reopened = a.reopened_offline(&server);
    assert_eq!(block_on(reopened.download_file(g, photo, file.clone())).unwrap(), vec![7; 500]);
    drop(reopened);

    // With the network back one sync uploads the file and then pushes the
    // photo that names it; the other device fetches it.
    server.set_offline(false);
    let report = a.sync();
    assert_eq!(report.files_uploaded, 1, "{report:?}");
    assert!(server.bucket_has(&blob_key(g, photo, "full")) && on_server(photo));
    assert!(a.storage.keys("f/".to_owned()).is_empty() && pending(&a, g).is_empty());
    b.sync();
    assert_eq!(block_on(b.core.download_file(g, photo, file.clone())).unwrap(), vec![7; 500]);
    assert_eq!(a.sync().files_uploaded, 0);

    // The bucket fails: the file waits, and with it the photo that names
    // it and the comment made under that photo; a post beside them goes.
    server.set_outage_of(ServerPart::Bucket, true);
    let second = a.create(g, Some(album), empty());
    let waiting = block_on(a.core.attach_file(g, second, "full".into(), vec![8; 500])).unwrap();
    a.edit(g, second, photo_with(waiting.clone()));
    let under = a.create(g, Some(second), ObjectBody::Comment(Comment { text: "look".into() }));
    let beside = a.create(g, None, post("meanwhile"));
    let report = block_on(a.core.sync()).unwrap();
    assert_eq!(report.files_uploaded, 0);
    assert!(report.failed.len() == 1 && report.failed[0].contains("file of") && report.failed[0].contains("unavailable"), "{report:?}");
    assert_eq!(sorted(pending(&a, g)), sorted(vec![second, under]));
    assert!(on_server(beside) && !on_server(second) && !on_server(under));
    b.sync();
    assert!(block_on(b.core.read_object(g, beside)).is_some() && block_on(b.core.read_object(g, second)).is_none());
    server.set_outage_of(ServerPart::Bucket, false);
    let report = a.sync();
    assert_eq!(report.files_uploaded, 1);
    assert!(pending(&a, g).is_empty() && on_server(second) && on_server(under));
    b.sync();
    assert_eq!(block_on(b.core.download_file(g, second, waiting)).unwrap(), vec![8; 500]);

    // A sync between `attach_file` and the write that names the file
    // neither uploads nor drops it.
    let third = a.create(g, Some(album), empty());
    let late = block_on(a.core.attach_file(g, third, "full".into(), vec![9; 500])).unwrap();
    assert_eq!(a.sync().files_uploaded, 0);
    assert!(!server.bucket_has(&blob_key(g, third, "full")) && on_server(third));
    a.edit(g, third, photo_with(late));
    assert_eq!(a.sync().files_uploaded, 1);
    assert!(server.bucket_has(&blob_key(g, third, "full")));

    // A file the storage service will never take refuses the write that
    // names it, which is told; nothing waits after.
    let huge = a.create(g, Some(album), empty());
    let over = block_on(a.core.attach_file(g, huge, "full".into(), vec![0; crate::harness::SLOT_MAX_BYTES as usize - 39])).unwrap();
    a.edit(g, huge, photo_with(over));
    let report = a.sync();
    assert_eq!(report.writes_refused.iter().map(|r| (r.object_id, r.write.as_str())).collect::<Vec<_>>(), vec![(huge, "create")], "{report:?}");
    assert!(report.writes_refused[0].reason.contains("cap"), "{report:?}");
    assert!(block_on(a.core.read_object(g, huge)).is_none() && a.storage.keys("f/".to_owned()).is_empty() && !on_server(huge));

    // An object deleted before its file went takes the file along; a
    // file uploaded outright replaces what waited for its slot; a viewer
    // attaches nothing.
    let gone = a.create(g, Some(album), empty());
    let never = block_on(a.core.attach_file(g, gone, "full".into(), vec![1; 10])).unwrap();
    a.edit(g, gone, photo_with(never));
    block_on(a.core.delete_object(g, gone)).unwrap();
    assert_eq!(a.sync().files_uploaded, 0);
    assert!(a.storage.keys("f/".to_owned()).is_empty() && !server.bucket_has(&blob_key(g, gone, "full")));
    let fourth = a.create(g, Some(album), empty());
    block_on(a.core.attach_file(g, fourth, "full".into(), vec![2; 10])).unwrap();
    let direct = block_on(a.core.upload_file(g, fourth, "full".into(), vec![3; 10])).unwrap();
    a.edit(g, fourth, photo_with(direct.clone()));
    assert!(a.storage.keys("f/".to_owned()).is_empty());
    assert_eq!(a.sync().files_uploaded, 0);
    b.sync();
    assert_eq!(block_on(b.core.download_file(g, fourth, direct)).unwrap(), vec![3; 10]);
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    assert!(matches!(block_on(b.core.attach_file(g, fourth, "full".into(), vec![4; 10])), Err(CoreError::Forbidden { .. })));
    assert!(b.storage.keys("f/".to_owned()).is_empty());
}

// ---- F37: a file the bucket lost ----

#[test]
fn f37_a_file_that_expired_from_the_bucket_is_put_back_by_a_holder() {
    let (server, a, b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let photo = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    let picture = vec![7u8; 1000];
    let file = block_on(a.core.upload_file(g, photo, "full".into(), picture.clone())).unwrap();
    a.edit(g, photo, ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(file.clone()), ..Default::default() }));
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.download_file(g, photo, file.clone())).unwrap(), picture);
    let key = blob_key(g, photo, "full");

    // Twenty-eight days on the bucket has dropped the file: a download
    // says so, and Bob's phone asks the group's other devices for it.
    server.advance(crate::harness::FILE_LIFETIME_MS);
    server.expire_files();
    assert!(!server.bucket_has(&key));
    assert_eq!(api_code(block_on(b.core.download_file(g, photo, file.clone()))), "not_found");
    assert!(block_on(b.core.request_file(g, photo)).unwrap());
    assert!(block_on(b.core.request_file(g, photo)).unwrap(), "asked once");
    assert_eq!(server.relay.open_requests(g), 1);
    assert!(b.sync().files_answered.is_empty(), "nobody has answered yet");

    // Anna's sync is told which file is wanted and serves nothing by
    // itself: the bytes are her shell's. What is not that file is refused;
    // the file goes back under its key and the request is complete.
    let report = a.sync();
    assert_eq!(report.files_wanted, vec![FileWanted { group_id: g, object_id: photo, file: file.clone() }]);
    assert_eq!(report.history_served, 0);
    assert!(!server.bucket_has(&key));
    assert!(matches!(block_on(a.core.supply_file(g, photo, vec![8; 1000])), Err(CoreError::Crypto { .. })));
    assert!(matches!(block_on(a.core.supply_file(g, album, picture.clone())), Err(CoreError::Invalid { .. })), "an album names no file");
    assert!(!server.bucket_has(&key));
    assert!(block_on(a.core.supply_file(g, photo, picture.clone())).unwrap());
    assert!(server.bucket_has(&key));
    assert_eq!(server.relay.open_requests(g), 0);
    assert!(!block_on(a.core.supply_file(g, photo, picture.clone())).unwrap(), "nothing left to answer: nothing is sent");
    assert!(a.sync().files_wanted.is_empty());

    // Bob's next sync says the file is back, once; the same reference
    // downloads it.
    assert_eq!(b.sync().files_answered, vec![FileAnswer { group_id: g, object_id: photo, restored: true }]);
    assert!(b.sync().files_answered.is_empty());
    assert_eq!(block_on(b.core.download_file(g, photo, file.clone())).unwrap(), picture);

    // A viewer answers no request: the relay takes an answer only from a
    // role that writes, so Bob, read-only now, is told of no file to put
    // back and is refused when he tries. Anna's request, which survived a
    // restart of her phone, waits; a member again, Bob answers it.
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    server.advance(crate::harness::FILE_LIFETIME_MS);
    server.expire_files();
    assert!(block_on(a.core.request_file(g, photo)).unwrap());
    let reopened = a.reopened(&server);
    assert!(block_on(reopened.request_file(g, photo)).unwrap());
    assert_eq!(server.relay.open_requests(g), 1, "the request was kept, not made again");
    assert!(b.sync().files_wanted.is_empty(), "a viewer is asked for nothing");
    assert!(matches!(block_on(b.core.supply_file(g, photo, picture.clone())), Err(CoreError::Forbidden { .. })));
    assert!(!server.bucket_has(&key));
    assert_eq!(server.relay.open_requests(g), 1, "and the request stands");
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    assert_eq!(b.sync().files_wanted.len(), 1);
    assert!(block_on(b.core.supply_file(g, photo, picture.clone())).unwrap());
    let report = block_on(reopened.sync()).unwrap();
    assert_eq!(report.files_answered, vec![FileAnswer { group_id: g, object_id: photo, restored: true }], "{report:?}");
    assert_eq!(block_on(reopened.download_file(g, photo, file.clone())).unwrap(), picture);
    drop(reopened);

    // What cannot be asked for: an object that names no file, one the
    // device does not hold, one that never reached the server.
    assert!(matches!(block_on(b.core.request_file(g, album)), Err(CoreError::Invalid { .. })));
    assert!(matches!(block_on(b.core.request_file(g, Uuid::from_u128(9))), Err(CoreError::Unknown { .. })));

    // Nobody answers: the relay drops the request after its 28 days, and
    // the requester is told the file is gone.
    server.advance(crate::harness::FILE_LIFETIME_MS);
    server.expire_files();
    assert!(block_on(b.core.request_file(g, photo)).unwrap());
    server.advance(crate::harness::WINDOW_MS + 3_600_000);
    server.sweep();
    let report = block_on(b.core.sync()).unwrap();
    assert_eq!(report.files_answered, vec![FileAnswer { group_id: g, object_id: photo, restored: false }], "{report:?}");
    assert!(b.storage.keys("q/".to_owned()).is_empty());

    // In a group no other device holds, there is nobody to ask.
    let c = Device::new(&server, 3, CARL, NOON);
    let alone = block_on(c.core.create_group(None)).unwrap();
    let pictures = c.create(alone, None, ObjectBody::Album(Album { title: "Mine".into(), cover_photo_id: None }));
    let share = c.create(alone, Some(pictures), ObjectBody::Photo(Photo { width: 1, height: 1, ..Default::default() }));
    let full = block_on(c.core.upload_file(alone, share, "full".into(), vec![1; 50])).unwrap();
    c.edit(alone, share, ObjectBody::Photo(Photo { width: 1, height: 1, full: Some(full), ..Default::default() }));
    assert!(matches!(block_on(c.core.request_file(alone, share)), Err(CoreError::Unknown { .. })), "not on the server yet");
    c.sync();
    assert!(!block_on(c.core.request_file(alone, share)).unwrap());
    assert!(c.storage.keys("q/".to_owned()).is_empty());
}

// ---- F38: a note open across a sync ----

#[test]
fn f38_a_note_session_saves_against_what_the_editor_started_from() {
    let (_server, a, b, g) = two_in_a_group();
    let note = a.create(g, None, ObjectBody::Note(Note { title: "List".into() }));
    assert!(block_on(a.core.save_note(g, note, "milk\n".into())).unwrap());
    a.sync();
    b.sync();

    // Bob opens the note and types above the first line while Anna adds a
    // line below it; Bob's sync pulls hers under his open editor.
    let open = block_on(b.core.open_note(g, note)).unwrap();
    assert_eq!((open.text.as_str(), open.saved, open.merged), ("milk\n", false, false));
    assert!(block_on(a.core.save_note(g, note, "milk\nbread\n".into())).unwrap());
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), "milk\nbread\n");

    // The session's save is an update against what the editor started
    // from: both changes stand, and the answer is what the editor shows
    // now. (`save_note` with the same text would have deleted Anna's
    // line: it diffs against the note as it is.)
    let saved = block_on(b.core.save_note_session(open.session_id, "eggs\nmilk\n".into())).unwrap();
    assert_eq!((saved.text.as_str(), saved.saved, saved.merged), ("eggs\nmilk\nbread\n", true, true));
    assert_ne!(saved.session_id, open.session_id);
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), "eggs\nmilk\nbread\n");

    // Continuing from the answer: the next save adds only what was typed
    // since, and one with nothing new writes nothing.
    let next = block_on(b.core.save_note_session(saved.session_id, "eggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!((next.text.as_str(), next.saved, next.merged), ("eggs\nmilk\nbread\ntea\n", true, false));
    let idle = block_on(b.core.save_note_session(next.session_id, "eggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!((idle.saved, idle.merged), (false, false));
    b.sync();
    a.sync();
    assert_eq!(block_on(a.core.read_note(g, note)).unwrap(), "eggs\nmilk\nbread\ntea\n");

    // The person typed on while a save ran: the editor keeps the session
    // it saved from, which now stands on that save, so the second save
    // adds only the rest and nothing is written twice.
    let session = block_on(a.core.open_note(g, note)).unwrap();
    assert!(block_on(b.core.save_note(g, note, "eggs\nmilk\nbread\ntea\nsalt\n".into())).unwrap());
    b.sync();
    a.sync();
    let first = block_on(a.core.save_note_session(session.session_id, "CAKE\neggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!(first.text, "CAKE\neggs\nmilk\nbread\ntea\nsalt\n");
    let second = block_on(a.core.save_note_session(session.session_id, "CAKE\njam\neggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!(second.text, "CAKE\njam\neggs\nmilk\nbread\ntea\nsalt\n");
    block_on(a.core.close_note_session(first.session_id));
    block_on(a.core.close_note_session(session.session_id));
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), "CAKE\njam\neggs\nmilk\nbread\ntea\nsalt\n");

    // Two editors open offline at once merge like two `save_note`s (F26).
    let (sa, sb) = (block_on(a.core.open_note(g, note)).unwrap(), block_on(b.core.open_note(g, note)).unwrap());
    block_on(a.core.save_note_session(sa.session_id, format!("{}a\n", sa.text))).unwrap();
    block_on(b.core.save_note_session(sb.session_id, format!("top\n{}", sb.text))).unwrap();
    a.sync();
    b.sync();
    a.sync();
    let merged = block_on(a.core.read_note(g, note)).unwrap();
    assert_eq!(merged, format!("top\n{}a\n", sa.text));
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), merged);

    // A closed session, one that never was, a post that is no note, a
    // viewer's save and a note that is gone.
    assert!(matches!(block_on(a.core.save_note_session(session.session_id, "x".into())), Err(CoreError::Invalid { .. })));
    assert!(matches!(block_on(a.core.save_note_session(Uuid::from_u128(5), "x".into())), Err(CoreError::Invalid { .. })));
    let other = a.create(g, None, post("no note"));
    assert!(matches!(block_on(a.core.open_note(g, other)), Err(CoreError::Unknown { .. })));
    let viewer = block_on(b.core.open_note(g, note)).unwrap();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    assert!(matches!(block_on(b.core.save_note_session(viewer.session_id, "no".into())), Err(CoreError::Forbidden { .. })));
    assert_eq!(block_on(b.core.open_note(g, note)).unwrap().text, merged, "a viewer reads");
    let last = block_on(a.core.open_note(g, note)).unwrap();
    block_on(a.core.delete_object(g, note)).unwrap();
    assert!(matches!(block_on(a.core.save_note_session(last.session_id, "late".into())), Err(CoreError::Unknown { .. })));

    // The core keeps the newest sessions only.
    let note = a.create(g, None, ObjectBody::Note(Note { title: "Many".into() }));
    let first = block_on(a.core.open_note(g, note)).unwrap();
    for _ in 0..NOTE_SESSIONS {
        block_on(a.core.open_note(g, note)).unwrap();
    }
    assert!(matches!(block_on(a.core.save_note_session(first.session_id, "x".into())), Err(CoreError::Invalid { .. })));
}

// ---- F44: a write the server refuses for good ----

#[test]
fn f44_a_write_the_server_refuses_for_good_leaves_the_outbox_and_is_told() {
    let (server, a, b, g) = two_in_a_group();
    let list = a.create(g, None, ObjectBody::TodoList(TodoList { title: "Groceries".into() }));
    let mine = b.create(g, None, post("Bob's post"));
    b.sync();
    a.sync();
    let reply = a.create(g, Some(mine), ObjectBody::Comment(Comment { text: "under Bob's".into() }));
    a.sync();
    b.sync();
    let before = block_on(b.core.list_objects(g));

    // Bob, offline: a new post, a renamed list, and his post deleted with
    // Anna's comment under it. Meanwhile Anna makes him a viewer.
    let written = b.create(g, None, post("written offline"));
    b.edit(g, list, ObjectBody::TodoList(TodoList { title: "Renamed offline".into() }));
    block_on(b.core.delete_object(g, mine)).unwrap();
    assert!(block_on(b.core.read_object(g, reply)).is_none(), "the cascade");
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();

    // The sync does not fail: every write is refused for good, named with
    // why, and the objects are as the server has them.
    let report = b.sync();
    let mut refused = report.writes_refused.clone();
    refused.sort_by_key(|r| [written, list, mine, reply].iter().position(|id| *id == r.object_id));
    let told: Vec<(Uuid, &str, Option<&ObjectBody>)> = refused.iter().map(|r| (r.object_id, r.write.as_str(), r.body.as_ref())).collect();
    assert_eq!(
        told,
        vec![
            (written, "create", Some(&post("written offline"))),
            (list, "edit", Some(&ObjectBody::TodoList(TodoList { title: "Renamed offline".into() }))),
            (mine, "delete", None),
            (reply, "delete", None),
        ],
        "{report:?}"
    );
    assert!(refused.iter().all(|r| r.group_id == g && r.reason.contains("viewer")), "{refused:?}");
    assert_eq!(report.changed, vec![g]);
    assert!(pending(&b, g).is_empty());
    assert_eq!(block_on(b.core.list_objects(g)), before, "what Bob holds is what the server has");
    assert!(block_on(b.core.read_object(g, written)).is_none());

    // The group goes on syncing; nothing is told twice; a viewer's next
    // write is refused before the outbox.
    let later = a.create(g, None, post("after"));
    a.sync();
    let report = b.sync();
    assert!(report.writes_refused.is_empty(), "{report:?}");
    assert!(block_on(b.core.read_object(g, later)).is_some());
    assert!(matches!(block_on(b.core.create_object(g, None, post("no"))), Err(CoreError::Forbidden { .. })));
    assert_eq!(block_on(a.core.list_objects(g)).len(), block_on(b.core.list_objects(g)).len());

    // What may still land stays: an outage keeps a member's write in the
    // outbox, and the next sync sends it.
    let offline = a.create(g, None, post("during the outage"));
    server.set_outage(true);
    assert_eq!(api_code(block_on(a.core.sync())), "unavailable");
    assert_eq!(pending(&a, g), vec![offline]);
    server.set_outage(false);
    let report = a.sync();
    assert!(report.writes_refused.is_empty() && pending(&a, g).is_empty(), "{report:?}");

    // A restart between the write and the refusal changes nothing: the
    // outbox, and what a refused delete puts back, are in the storage.
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    b.sync();
    block_on(b.core.delete_object(g, mine)).unwrap();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    let reopened = b.reopened(&server);
    let report = block_on(reopened.sync()).unwrap();
    assert_eq!(report.writes_refused.iter().map(|r| r.write.as_str()).collect::<Vec<_>>(), vec!["delete", "delete"], "{report:?}");
    assert!(block_on(reopened.read_object(g, mine)).is_some() && block_on(reopened.read_object(g, reply)).is_some());
}

// ---- A singleton made again ----

#[test]
fn a_reaction_taken_back_and_given_again_is_there() {
    let (server, a, b, g) = two_in_a_group();
    let sunset = a.create(g, None, post("sunset"));
    a.sync();
    b.sync();
    let reaction = |emoji: &str| ObjectBody::Reaction(Reaction { emoji: emoji.into() });
    let r = b.create(g, Some(sunset), reaction("+1"));
    b.sync();
    block_on(b.core.delete_object(g, r)).unwrap();
    b.sync();

    // Given again while Bob holds the tombstone: an un-delete on its seq,
    // not a create the tombstone drops.
    assert_eq!(b.create(g, Some(sunset), reaction("heart")), r);
    assert!(block_on(b.core.read_object(g, r)).is_some_and(|v| v.pending));
    let report = b.sync();
    assert!(report.edits_dropped.is_empty(), "{report:?}");
    a.sync();
    assert_eq!(block_on(a.core.read_object(g, r)).map(|v| v.body), Some(reaction("heart")));

    // Taken back and given again once every device passed the tombstone,
    // so Bob dropped it, while the server still holds it: the create meets
    // the tombstone and goes again on its seq.
    block_on(b.core.delete_object(g, r)).unwrap();
    b.sync();
    a.sync();
    b.sync();
    assert!(block_on(b.core.inner.lock()).store.row(g, r).is_none(), "Bob dropped the tombstone");
    assert!(server.relay.log(g).iter().any(|e| e.id == r && e.deleted), "the server still has it");
    b.create(g, Some(sunset), reaction("wave"));
    let report = b.sync();
    assert!(report.edits_dropped.is_empty(), "{report:?}");
    a.sync();
    assert_eq!(block_on(a.core.read_object(g, r)).map(|v| v.body), Some(reaction("wave")));

    // Given and taken back before a sync: nothing goes, the tombstone stays.
    block_on(b.core.delete_object(g, r)).unwrap();
    b.sync();
    b.create(g, Some(sunset), reaction("x"));
    block_on(b.core.delete_object(g, r)).unwrap();
    assert!(pending(&b, g).is_empty() && block_on(b.core.read_object(g, r)).is_none());
    let before = server.relay.log(g);
    b.sync();
    assert_eq!(server.relay.log(g), before);

    // Refused for good (Bob is a viewer by the time it goes), an un-delete
    // leaves the tombstone, as the server has it.
    b.create(g, Some(sunset), reaction("again"));
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    let report = b.sync();
    assert_eq!(report.writes_refused.iter().map(|w| (w.object_id, w.write.as_str())).collect::<Vec<_>>(), vec![(r, "edit")], "{report:?}");
    assert!(block_on(b.core.read_object(g, r)).is_none());
    assert!(block_on(b.core.inner.lock()).store.row(g, r).is_some_and(|row| row.deleted && row.seq != 0));

    // Taken back and given again before a sync withdraws the delete: the
    // write is an edit of the row the server has, which a refusal leaves.
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    b.sync();
    b.create(g, Some(sunset), reaction("+1"));
    b.sync();
    block_on(b.core.delete_object(g, r)).unwrap();
    b.create(g, Some(sunset), reaction("changed my mind"));
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    let report = b.sync();
    assert_eq!(report.writes_refused.len(), 1, "{report:?}");
    assert_eq!(block_on(b.core.read_object(g, r)).map(|v| v.body), Some(reaction("+1")), "the server's row");
}

// ---- What a sync could not do, typed ----

#[test]
fn a_sync_says_what_kind_of_failure_stopped_each_part() {
    let (server, a, _b, g) = two_in_a_group();
    let photo = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let photo = a.create(g, Some(photo), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    let file = block_on(a.core.attach_file(g, photo, "full".into(), vec![3; 64])).unwrap();
    a.edit(g, photo, ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(file), ..Default::default() }));

    // The storage down: the file waits, said as an outage for the group;
    // the text says the same as before.
    server.set_outage_of(ServerPart::Storage, true);
    let report = block_on(a.core.sync()).unwrap();
    assert_eq!(report.failed.len(), 1, "{report:?}");
    assert!(report.failed[0].starts_with(&format!("{g}: file of {photo}: ")), "{report:?}");
    assert_eq!(report.failures, vec![SyncFailure { group_id: Some(g), kind: SyncFailureKind::Unreachable }]);
    server.set_outage_of(ServerPart::Storage, false);
    let report = a.sync();
    assert!(report.failures.is_empty() && report.files_uploaded == 1, "{report:?}");

    // How each error the core has is told.
    let kind = |e: CoreError| SyncFailureKind::of(&e);
    assert_eq!(kind(CoreError::Api { code: "unavailable".into(), detail: "down".into() }), SyncFailureKind::Unreachable);
    assert_eq!(kind(CoreError::Api { code: "internal".into(), detail: "boom".into() }), SyncFailureKind::ServerFailed { detail: "boom".into() });
    assert_eq!(kind(CoreError::Api { code: "permission_denied".into(), detail: "not a member".into() }), SyncFailureKind::Refused { code: "permission_denied".into(), detail: "not a member".into() });
    assert_eq!(kind(CoreError::NoKey { group_id: g }), SyncFailureKind::NoKey);
    assert_eq!(kind(CoreError::Crypto { detail: "did not open".into() }), SyncFailureKind::Other { detail: "did not open".into() });
}

// ---- An old reader does not rewrite a newer object ----

/// A value a newer version of the app wrote: `body` at `schema_version`,
/// with a field number this core does not know, pushed by `writer` as is.
fn newer_vector(server: &ModelServer, writer: &Device, g: Uuid, object_type: ObjectType, schema_version: u32, body: Vec<crate::wire::Field>) -> Uuid {
    let id = Uuid::from_u128(0x5EC0_0000 + u128::from(schema_version) + u128::from(object_type.number()) * 16);
    let mut fields = Meta { parent_id: None, author: writer.user, authored_at: NOON, edited_at: NOON }.to_fields();
    fields.extend(body);
    fields.push(crate::wire::Field { number: 99, value: crate::wire::Value::Bytes(b"a field from the future".to_vec()) });
    let inner = block_on(writer.core.inner.lock());
    let (key_id, key) = inner.keyring.latest(g).expect("the writer holds the group");
    let header = crate::envelope::Header { object_type: object_type.number(), schema_version, key_id };
    let sealed = crate::envelope::Envelope::seal(key, g, id, header, &crate::wire::encode(&fields), &mut CoreRng::from_seed([schema_version as u8; 32])).encode();
    let pushed = block_on(server.relay.push_objects(inner.device_id, g, vec![crate::relay::PushEntry { id, value: Some(sealed), base_seq: 0, deleted: false }], false)).unwrap();
    assert!(matches!(pushed, crate::relay::PushResult::Accepted { ref accepted, .. } if accepted.len() == 1), "{pushed:?}");
    id
}

#[test]
fn an_old_reader_shows_a_newer_object_and_never_rewrites_it() {
    let (server, a, b, g) = two_in_a_group();
    // A photo at version 3 (this core writes 2) and a post at 2 (this
    // core writes 1), both Anna's.
    let photo = newer_vector(&server, &a, g, ObjectType::Photo, 3, Photo { width: 4, height: 3, caption: "from the future".into(), ..Default::default() }.to_fields());
    let note = newer_vector(&server, &a, g, ObjectType::Post, 2, Post { text: "hello from the future".into() }.to_fields());
    a.sync();
    b.sync();

    // Read as far as it is known, on both phones.
    for device in [&a, &b] {
        let shown = block_on(device.core.read_object(g, photo)).expect("a newer object is shown");
        assert!(matches!(&shown.body, ObjectBody::Photo(p) if p.caption == "from the future" && p.width == 4), "{shown:?}");
        assert!(matches!(block_on(device.core.read_object(g, note)).map(|v| v.body), Some(ObjectBody::Post(p)) if p.text == "hello from the future"));
    }

    // Never rewritten: refused before the outbox, typed, by the author too.
    let edited = Photo { width: 4, height: 3, caption: "edited".into(), ..Default::default() };
    let refused = block_on(b.core.edit_object(g, photo, ObjectBody::Photo(edited.clone())));
    assert_eq!(refused, Err(CoreError::NewerObject { id: photo, schema_version: 3, supported_version: 2 }));
    assert_eq!(refused.unwrap_err().kind(), "newer_object");
    assert_eq!(block_on(a.core.edit_object(g, note, post("edited"))), Err(CoreError::NewerObject { id: note, schema_version: 2, supported_version: 1 }));
    assert!(pending(&a, g).is_empty() && pending(&b, g).is_empty(), "no write reached the outbox");
    let before = server.relay.log(g);
    a.sync();
    b.sync();
    assert_eq!(server.relay.log(g), before, "the server holds what the newer app wrote");

    // A deletion rewrites nothing and goes; an object at this core's own
    // version is edited as ever.
    block_on(b.core.delete_object(g, photo)).unwrap();
    b.sync();
    let mine = a.create(g, None, ObjectBody::Album(Album { title: "Now".into(), cover_photo_id: None }));
    let current = a.create(g, Some(mine), ObjectBody::Photo(Photo { width: 1, height: 1, ..Default::default() }));
    a.sync();
    b.sync();
    b.edit(g, current, ObjectBody::Photo(edited));
}

// ---- A refused note's writing, in words ----

#[test]
fn a_refused_note_update_says_what_the_note_said() {
    let (_server, a, b, g) = two_in_a_group();
    let note = a.create(g, None, ObjectBody::Note(Note { title: "Packing".into() }));
    assert!(block_on(a.core.save_note(g, note, "tent\n".into())).unwrap());
    a.sync();
    b.sync();
    // Bob writes while he is a member; he is a viewer by the time it goes.
    assert!(block_on(b.core.save_note(g, note, "tent\nstove\n".into())).unwrap());
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    let report = b.sync();
    let refused: Vec<(&str, Option<&str>)> = report.writes_refused.iter().map(|r| (r.write.as_str(), r.text.as_deref())).collect();
    assert_eq!(refused, vec![("create", Some("tent\nstove\n"))], "{report:?}");
    assert!(matches!(report.writes_refused[0].body, Some(ObjectBody::NoteUpdate(_))));
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), "tent\n", "the note is as the server has it");

    // Any other write says nothing more than its body.
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    b.sync();
    b.create(g, None, post("soon a viewer's"));
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    let report = b.sync();
    assert!(report.writes_refused.len() == 1 && report.writes_refused[0].text.is_none(), "{report:?}");
}
