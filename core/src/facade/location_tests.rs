//! Live location through the whole facade: phones over the in-memory
//! server, nothing mocked (`docs/01-deappje/03-testing.md`, F98).

use uuid::Uuid;

use super::derived_tests::{ANNA, BOB, Device, NOON, two_in_a_group};
use super::*;
use crate::harness::{ModelServer, Wakeup, block_on};
use crate::location::{LiveLocation, MIN_INTERVAL_MS, STALE_AFTER_MS};

const MINUTE: i64 = 60_000;
const HOUR: i64 = 60 * MINUTE;

/// A latitude this many metres north of 52°N, along the meridian.
fn north(metres: f64) -> f64 {
    52.0 + (metres / 6_371_008.8_f64).to_degrees()
}

/// A fix `metres` north of where the walk starts, taken at `at`.
fn fix(device: &Device, metres: f64, at: i64) -> LocationFixReport {
    block_on(device.core.location_fix(north(metres), 5.0, 8.0, at)).unwrap()
}

fn shown(device: &Device, g: Uuid) -> Vec<LiveLocation> {
    block_on(device.core.live_locations(g))
}

fn pending(device: &Device, g: Uuid) -> usize {
    block_on(device.core.inner.lock()).store.group(g).map_or(0, |group| group.outbox.len())
}

/// The position's row on the server: (seq, deleted).
fn on_server(server: &ModelServer, g: Uuid, id: Uuid) -> Option<(i64, bool)> {
    server.relay.log(g).into_iter().find(|e| e.id == id).map(|e| (e.seq, e.deleted))
}

fn woken(server: &ModelServer, device: &Device) -> usize {
    let id = block_on(device.core.device_id());
    server.relay.take_wakeups(id).into_iter().filter(|w| matches!(w, Wakeup::HeadAdvanced { .. })).count()
}

fn post(text: &str) -> ObjectBody {
    ObjectBody::Post(Post { text: text.into() })
}

// ---- F98: live location (the core) ----

#[test]
fn f98_a_position_is_written_quiet_by_its_member_and_taken_down_at_its_end() {
    let (server, a, b, g) = two_in_a_group();
    let anna = ids::location(g, ANNA);
    woken(&server, &a);
    woken(&server, &b);

    // Sharing writes nothing by itself; the first fix does, and its push
    // is quiet: the server wakes nobody for it.
    let until = NOON + HOUR;
    block_on(a.core.share_location(g, until)).unwrap();
    assert_eq!(block_on(a.core.sharing()), vec![LocationSharing { group_id: g, until_ms: until }]);
    assert_eq!(pending(&a, g), 0, "no position before the first fix");
    assert_eq!(fix(&a, 0.0, NOON), LocationFixReport { written: vec![g], ended: vec![] });
    a.sync();
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| !deleted));
    assert_eq!(server.relay.quiet_pushes(), vec![vec![anna]]);
    assert_eq!(woken(&server, &b), 0, "nobody is woken for a position");
    b.sync();
    let seen = shown(&b, g);
    assert_eq!(seen.len(), 1, "{seen:?}");
    assert_eq!((seen[0].user_id, seen[0].until_ms, seen[0].recorded_at_ms, seen[0].mine), (ANNA, until, NOON, false));
    assert!((seen[0].geo.lat - north(0.0)).abs() < 1e-12 && seen[0].accuracy_m == 8.0);
    assert!(shown(&a, g)[0].mine, "her own, on her phone");

    // Within a minute of the last write, or less than 50 metres from it:
    // nothing. After both: written.
    a.clock.advance(30_000);
    assert!(fix(&a, 120.0, NOON + 30_000).written.is_empty(), "within the minute");
    a.clock.advance(2 * MINUTE);
    assert!(fix(&a, 30.0, NOON + 2 * MINUTE).written.is_empty(), "less than 50 metres");
    assert!(fix(&a, 49.0, NOON + 2 * MINUTE + 1).written.is_empty(), "still less than 50 metres");
    assert_eq!(fix(&a, 80.0, NOON + 2 * MINUTE + MIN_INTERVAL_MS / 2).written, vec![g], "both");
    assert!(fix(&a, 200.0, NOON + 2 * MINUTE + MIN_INTERVAL_MS).written.is_empty(), "a minute after the last write, not the last fix");
    a.sync();
    b.sync();
    b.clock.advance(4 * MINUTE);
    let seen = shown(&b, g);
    assert!((seen[0].geo.lat - north(80.0)).abs() < 1e-12, "{seen:?}");
    assert_eq!((seen[0].recorded_at_ms, seen[0].age_ms), (NOON + 2 * MINUTE + MIN_INTERVAL_MS / 2, MINUTE + MINUTE / 2), "how old, on Bob's clock");

    // A position never rides with another write: the post wakes Bob, the
    // position goes in a quiet push of its own.
    a.clock.advance(5 * MINUTE);
    a.create(g, None, post("at the station"));
    assert_eq!(fix(&a, 400.0, a.clock.now_ms()).written, vec![g]);
    a.sync();
    assert_eq!(woken(&server, &b), 1, "the post's push");
    assert!(server.relay.quiet_pushes().iter().all(|push| push == &vec![anna]), "{:?}", server.relay.quiet_pushes());
    assert_eq!(server.relay.quiet_pushes().len(), 3);

    // Another member's write is refused before anything leaves the phone.
    b.sync();
    for refused in [
        block_on(b.core.delete_object(g, anna)),
        block_on(b.core.edit_object(g, anna, post("mine now"))),
        block_on(b.core.create_object_with_id(g, anna, None, post("mine now"))),
    ] {
        assert!(matches!(refused, Err(CoreError::Forbidden { .. })), "{refused:?}");
    }
    assert_eq!(pending(&b, g), 0);
    assert_eq!(shown(&b, g)[0].user_id, ANNA);

    // In no timeline, unread count or export.
    let timeline = block_on(b.core.timeline(g, Vec::new(), 0, 0));
    assert!(timeline.iter().all(|e| !e.object_ids.contains(&anna) && e.subject_id != Some(anna)), "{timeline:?}");
    assert!(block_on(b.core.list_objects(g)).iter().all(|o| o.id != anna));
    assert_eq!(block_on(b.core.unread(g)).total, 1, "the post alone");
    let bundle = block_on(b.core.export_group(g)).unwrap();
    let files = crate::zip::read_stored(&bundle.bytes).unwrap();
    assert!(files.iter().all(|(_, bytes)| !String::from_utf8_lossy(bytes).contains(&anna.to_string())), "the position is in the export");

    // `stop_sharing` takes it down for everyone.
    block_on(a.core.stop_sharing(g)).unwrap();
    assert!(block_on(a.core.sharing()).is_empty());
    assert!(shown(&a, g).is_empty());
    a.sync();
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| deleted));
    assert_eq!(server.relay.quiet_pushes().last(), Some(&vec![anna]), "a tombstone is quiet too");
    b.sync();
    assert!(shown(&b, g).is_empty());
    assert!(fix(&a, 900.0, a.clock.now_ms()).written.is_empty(), "not sharing: a fix writes nothing");

    // Sharing again un-deletes it, on the tombstone's seq.
    let until = a.clock.now_ms() + 15 * MINUTE;
    block_on(a.core.share_location(g, until)).unwrap();
    assert_eq!(fix(&a, 900.0, a.clock.now_ms()).written, vec![g]);
    a.sync();
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| !deleted));
    b.sync();
    assert_eq!(shown(&b, g).iter().map(|l| (l.user_id, l.until_ms)).collect::<Vec<_>>(), vec![(ANNA, until)]);

    // Sharing longer moves the end at once, without a fix; an end not
    // ahead or more than 8 hours away is refused.
    let later = until + 30 * MINUTE;
    block_on(a.core.share_location(g, later)).unwrap();
    a.sync();
    b.sync();
    assert_eq!(shown(&b, g)[0].until_ms, later);
    assert!(matches!(block_on(a.core.share_location(g, a.clock.now_ms())), Err(CoreError::Invalid { .. })));
    assert!(matches!(block_on(a.core.share_location(g, a.clock.now_ms() + 9 * HOUR)), Err(CoreError::Invalid { .. })));
    assert!(matches!(block_on(a.core.location_fix(91.0, 5.0, 8.0, a.clock.now_ms())), Err(CoreError::Invalid { .. })));

    // Never shown past its end, synced or not.
    b.clock.advance(later - b.clock.now_ms());
    assert!(shown(&b, g).is_empty(), "past its end on Bob's phone, before anyone took it down");

    // A fix at or after the end ends it.
    a.clock.advance(later - a.clock.now_ms());
    assert_eq!(fix(&a, 2000.0, later), LocationFixReport { written: vec![], ended: vec![g] });
    assert!(block_on(a.core.sharing()).is_empty());
    a.sync();
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| deleted));
}

#[test]
fn f98_the_first_sync_after_the_end_or_an_hour_past_it_takes_a_position_down() {
    let (server, a, b, g) = two_in_a_group();
    let anna = ids::location(g, ANNA);

    // Anna's own phone, at its first sync after the end.
    block_on(a.core.share_location(g, NOON + 15 * MINUTE)).unwrap();
    fix(&a, 0.0, NOON);
    a.sync();
    a.clock.advance(16 * MINUTE);
    let report = a.sync();
    assert_eq!(report.sharing_ended, vec![g]);
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| deleted));
    assert!(block_on(a.core.sharing()).is_empty());

    // Anna's phone dies while it shares: the first device to sync more
    // than an hour past the end deletes the position, and not before.
    let until = a.clock.now_ms() + HOUR;
    block_on(a.core.share_location(g, until)).unwrap();
    fix(&a, 0.0, a.clock.now_ms());
    a.sync();
    b.sync();
    b.clock.advance(until + STALE_AFTER_MS - b.clock.now_ms());
    let report = b.sync();
    assert!(report.sharing_ended.is_empty());
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| !deleted), "an hour past it is not more than an hour");
    assert!(shown(&b, g).is_empty(), "but it shows nowhere");
    b.clock.advance(1);
    let quiet_before = server.relay.quiet_pushes().len();
    let report = b.sync();
    assert!(report.changed.contains(&g), "{report:?}");
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| deleted), "Bob took it down");
    assert_eq!(server.relay.quiet_pushes()[quiet_before..], [vec![anna]], "quiet, and alone");
    assert_eq!(pending(&b, g), 0);

    // Anna's phone comes back: its share has ended, and sharing again
    // writes on the tombstone Bob left.
    a.clock.advance(until + 2 * HOUR - a.clock.now_ms());
    let report = a.sync();
    assert_eq!(report.sharing_ended, vec![g]);
    block_on(a.core.share_location(g, a.clock.now_ms() + HOUR)).unwrap();
    assert_eq!(fix(&a, 0.0, a.clock.now_ms()).written, vec![g]);
    a.sync();
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| !deleted));
    b.clock.advance(a.clock.now_ms() - b.clock.now_ms());
    b.sync();
    assert_eq!(shown(&b, g).iter().map(|l| l.user_id).collect::<Vec<_>>(), vec![ANNA]);
}

#[test]
fn f98_a_viewer_shares_nothing_and_another_phone_of_the_member_does_not_write() {
    let (server, a, b, g) = two_in_a_group();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    assert!(matches!(block_on(b.core.share_location(g, NOON + HOUR)), Err(CoreError::Forbidden { .. })));

    // Anna's second phone holds the group but shares nothing: her
    // position is her first phone's to write.
    let a2 = Device::new(&server, 3, ANNA, NOON);
    a2.sync();
    for request in block_on(a.core.pending_key_requests()).unwrap() {
        block_on(a.core.approve_key_request(request.request_id)).unwrap();
    }
    a2.sync();
    block_on(a.core.share_location(g, NOON + HOUR)).unwrap();
    fix(&a, 0.0, NOON);
    a.sync();
    a2.sync();
    assert!(block_on(a2.core.sharing()).is_empty());
    assert!(fix(&a2, 500.0, NOON + 5 * MINUTE).written.is_empty());
    assert_eq!(shown(&a2, g).iter().map(|l| (l.user_id, l.mine)).collect::<Vec<_>>(), vec![(ANNA, true)]);

    // A reopened phone still shares, until when it said.
    let reopened = a.reopened(&server);
    assert_eq!(block_on(reopened.sharing()), vec![LocationSharing { group_id: g, until_ms: NOON + HOUR }]);
}

#[test]
fn f98_signing_out_ends_every_share_and_takes_the_positions_down() {
    let (server, a, b, g) = two_in_a_group();
    let anna = ids::location(g, ANNA);
    block_on(a.core.share_location(g, NOON + HOUR)).unwrap();
    fix(&a, 0.0, NOON);
    a.sync();
    b.sync();
    assert_eq!(shown(&b, g).len(), 1);

    // Signed out without a sync: the share is forgotten at once, here and
    // after a restart, and the position's tombstone waits for this person.
    block_on(a.core.logout()).unwrap();
    assert!(block_on(a.core.sharing()).is_empty());
    assert!(a.storage.keys("l/".to_owned()).is_empty(), "no share kept on the device");
    assert_eq!(pending(&a, g), 1, "the delete waits in the outbox");
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| !deleted));

    // Signed in again: the first sync takes it down for everyone.
    server.session("tok-again", ANNA);
    a.secrets.set_secret(SECRET_SESSION_TOKEN.to_owned(), "tok-again".to_owned());
    let again = a.reopened(&server);
    assert!(block_on(again.sharing()).is_empty());
    block_on(again.sync()).unwrap();
    assert!(on_server(&server, g, anna).is_some_and(|(_, deleted)| deleted));
    b.sync();
    assert!(shown(&b, g).is_empty());
}
