//! The derivations through the whole facade: devices over the in-memory
//! server, nothing mocked (`docs/01-deappje/03-testing.md`, F70-F79).

use std::sync::Arc;

use uuid::Uuid;

use super::*;
use crate::calendar::CalendarKind;
use crate::civil::{DAY_MS, Date, HOUR_MS};
use crate::harness::{ModelServer, block_on};
use crate::money::{Balance, ExpenseShare, Transfer};
use crate::pairing::PairingError;
use crate::shell::{FixedClock, MemorySecrets, MemoryStorage, SeededRandom, SoftwareDeviceKey};
use crate::timeline::{TimelineEntry, TimelineKind};
use crate::unread::{GroupSection, GroupUnread};

pub(super) const ORIGIN: &str = "https://app.example";

/// A device of the suite: a core over the model server with a clock the
/// test moves and the storage and secrets it would keep.
pub(super) struct Device {
    pub(super) core: Arc<Core>,
    pub(super) clock: Arc<FixedClock>,
    pub(super) storage: Arc<MemoryStorage>,
    pub(super) secrets: Arc<MemorySecrets>,
    pub(super) key: Arc<SoftwareDeviceKey>,
    pub(super) user: Uuid,
    pub(super) seed: u8,
}

impl Device {
    /// Signs in as `user` through a kept session token and registers.
    pub(super) fn new(server: &Arc<ModelServer>, seed: u8, user: Uuid, now_ms: i64) -> Device {
        let token = format!("tok-{seed}");
        server.session(&token, user);
        let secrets = Arc::new(MemorySecrets::new());
        secrets.set_secret(SECRET_SESSION_TOKEN.to_owned(), token);
        let key = Arc::new(SoftwareDeviceKey::generate(&mut CoreRng::from_seed([seed; 32])));
        let (storage, clock) = (Arc::new(MemoryStorage::new()), Arc::new(FixedClock::at(now_ms)));
        let core = Device::open(server, seed, &storage, &secrets, &key, &clock);
        let device = Device { core, clock, storage, secrets, key, user, seed };
        assert!(block_on(device.core.restore_session()).unwrap().is_some());
        block_on(device.core.register_device("ios".to_owned())).unwrap();
        device
    }

    pub(super) fn open(server: &Arc<ModelServer>, seed: u8, storage: &Arc<MemoryStorage>, secrets: &Arc<MemorySecrets>, key: &Arc<SoftwareDeviceKey>, clock: &Arc<FixedClock>) -> Arc<Core> {
        let transport: Arc<dyn Transport> = server.clone();
        Core::new(transport, storage.clone(), secrets.clone(), key.clone(), Arc::new(SeededRandom::new([seed; 32])), clock.clone(), ORIGIN.to_owned())
    }

    /// The same device after a restart: a new core over what it kept.
    pub(super) fn reopened(&self, server: &Arc<ModelServer>) -> Arc<Core> {
        let core = Device::open(server, self.seed, &self.storage, &self.secrets, &self.key, &self.clock);
        assert!(block_on(core.restore_session()).unwrap().is_some());
        core
    }

    /// The same device after a restart without a network: who was signed
    /// in is what the device remembers.
    pub(super) fn reopened_offline(&self, server: &Arc<ModelServer>) -> Arc<Core> {
        let core = Device::open(server, self.seed, &self.storage, &self.secrets, &self.key, &self.clock);
        assert!(block_on(core.known_session()).unwrap().is_some_and(|known| !known.fresh));
        core
    }

    pub(super) fn sync(&self) -> SyncReport {
        let report = block_on(self.core.sync()).unwrap();
        assert!(report.failed.is_empty(), "{report:?}");
        report
    }

    pub(super) fn create(&self, group: Uuid, parent: Option<Uuid>, body: ObjectBody) -> Uuid {
        block_on(self.core.create_object(group, parent, body)).unwrap()
    }

    pub(super) fn edit(&self, group: Uuid, id: Uuid, body: ObjectBody) {
        block_on(self.core.edit_object(group, id, body)).unwrap()
    }
}

pub(super) const ANNA: Uuid = Uuid::from_u128(0xA11A);
pub(super) const BOB: Uuid = Uuid::from_u128(0xB0B);
pub(super) const CARL: Uuid = Uuid::from_u128(0xCA41);
/// 2026-11-05 12:00 UTC.
pub(super) const NOON: i64 = 20_762 * DAY_MS + 12 * HOUR_MS;

/// Anna's and Bob's phones in one group, both holding it.
pub(super) fn two_in_a_group() -> (Arc<ModelServer>, Device, Device, Uuid) {
    let server = Arc::new(ModelServer::new(ORIGIN, [7; 32]));
    let a = Device::new(&server, 1, ANNA, NOON);
    let b = Device::new(&server, 2, BOB, NOON);
    let g = block_on(a.core.create_group(None)).unwrap();
    a.create(g, None, ObjectBody::GroupProfile(GroupProfile { name: "Us".into(), ..Default::default() }));
    a.sync();
    join(&a, &b, g);
    (server, a, b, g)
}

/// `joiner` joins `holder`'s group through an invite and holds it.
pub(super) fn join(holder: &Device, joiner: &Device, g: Uuid) {
    let link = block_on(holder.core.create_invite(g, "member".into(), 0, 0)).unwrap();
    holder.sync();
    block_on(joiner.core.join(link)).unwrap();
    for request in block_on(holder.core.pending_key_requests()).unwrap() {
        tap(holder, &request).unwrap();
    }
    joiner.sync();
    holder.sync();
    joiner.sync();
    assert_eq!(block_on(joiner.core.list_groups()).unwrap().iter().find(|v| v.id == g).map(|v| v.phase.clone()), Some("holder".to_owned()));
}

/// A tap on a request, as `holder`'s screen showed it.
pub(super) fn tap(holder: &Device, request: &PendingRequestView) -> Result<(), crate::approval::ApprovalError> {
    block_on(holder.core.approve_key_request(request.request_id, request.device_id, request.fingerprint.clone(), request.invite_verified))
}

fn photo() -> ObjectBody {
    ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() })
}

// ---- F70: the timeline ----

#[test]
fn f70_the_timeline_is_the_same_on_every_device_and_folds_activity() {
    let (server, a, b, g) = two_in_a_group();
    let post = a.create(g, None, ObjectBody::Post(Post { text: "We are here".into() }));
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    a.sync();
    b.sync();
    // Bob: a photo, a comment and a reaction under the post; twelve photos
    // into the album within the hour, a thirteenth more than an hour after
    // the first.
    b.clock.advance(60_000);
    let on_post = b.create(g, Some(post), photo());
    let comment = b.create(g, Some(post), ObjectBody::Comment(Comment { text: "nice".into() }));
    b.create(g, Some(post), ObjectBody::Reaction(Reaction { emoji: "+1".into() }));
    let mut photos = Vec::new();
    for _ in 0..12 {
        b.clock.advance(4 * 60_000);
        photos.push(b.create(g, Some(album), photo()));
    }
    b.clock.advance(20 * 60_000);
    let late = b.create(g, Some(album), photo());
    b.sync();
    a.sync();

    let on_a = block_on(a.core.timeline(g, Vec::new(), 0, 0));
    let on_b = block_on(b.core.timeline(g, Vec::new(), 0, 0));
    let shape = |entries: &[TimelineEntry]| entries.iter().map(|e| (e.kind, e.actor, e.count, e.at_ms, e.object_ids.clone(), e.subject_id)).collect::<Vec<_>>();
    assert_eq!(shape(&on_a), shape(&on_b), "one projection for every device");
    assert_eq!(on_a.iter().map(|e| (e.kind, e.count)).collect::<Vec<_>>(), vec![(TimelineKind::PhotoAdded, 1), (TimelineKind::PhotoAdded, 12), (TimelineKind::Post, 1), (TimelineKind::AlbumCreated, 1)]);
    assert_eq!(on_a[0].object_ids, vec![late]);
    assert_eq!(on_a[1].object_ids, photos.iter().rev().copied().collect::<Vec<_>>());
    assert_eq!((on_a[1].actor, on_a[1].subject_id, on_a[1].subject_type.as_str(), on_a[1].subject_title.as_str()), (Some(BOB), Some(album), "Album", "Summer"));
    let entry = &on_a[2];
    assert_eq!((entry.object_ids.clone(), entry.photo_ids.clone(), entry.comment_ids.clone(), entry.edited), (vec![post], vec![on_post], vec![comment], false));
    // The reaction is Bob's: his on his device, not Anna's on hers.
    assert_eq!(entry.reactions, vec![crate::timeline::ReactionCount { emoji: "+1".into(), count: 1, mine: false }]);
    assert!(on_b[2].reactions[0].mine);

    // The filter and the paging are the caller's.
    assert_eq!(block_on(a.core.timeline(g, vec![TimelineKind::Post], 0, 0)).len(), 1);
    assert_eq!(shape(&block_on(a.core.timeline(g, Vec::new(), 1, 2))), shape(&on_a[1..3]));

    // A subgroup's entries come with the parent's for a device that holds
    // it, and stay away from one that does not; the tree outlives a restart
    // without the server.
    let sub = block_on(a.core.create_group(Some(g))).unwrap();
    a.clock.advance(3 * HOUR_MS);
    let inside = a.create(sub, None, ObjectBody::Post(Post { text: "a present for Bob".into() }));
    a.sync();
    b.sync();
    let with_sub = block_on(a.core.timeline(g, Vec::new(), 0, 0));
    assert_eq!((with_sub[0].group_id, with_sub[0].object_ids.clone()), (sub, vec![inside]));
    assert_eq!(with_sub.len(), on_a.len() + 1);
    assert_eq!(shape(&block_on(b.core.timeline(g, Vec::new(), 0, 0))), shape(&on_a), "Bob is not in the subgroup");
    assert_eq!(block_on(a.core.timeline(sub, Vec::new(), 0, 0)).len(), 1);
    server.set_outage(true);
    let offline = a.reopened(&server);
    assert_eq!(shape(&block_on(offline.timeline(g, Vec::new(), 0, 0))), shape(&with_sub));
    server.set_outage(false);

    // A delete leaves no entry: a tombstone has nothing to describe.
    block_on(a.core.delete_object(g, album)).unwrap();
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.timeline(g, Vec::new(), 0, 0)).iter().map(|e| e.kind).collect::<Vec<_>>(), vec![TimelineKind::Post]);
}

// ---- F71: the calendar ----

fn at(year: i64, month: u32, day: u32, hour: i64) -> i64 {
    Date::new(year, month, day).expect("a date").to_ms() + hour * HOUR_MS
}

#[test]
fn f71_the_calendar_is_events_and_birthdays_with_yearly_expanded() {
    let (_server, a, b, g) = two_in_a_group();
    let dinner = a.create(g, None, ObjectBody::Event(Event { title: "Dinner".into(), starts: at(2026, 11, 20, 18), ends: at(2026, 11, 20, 22), location: "Home".into(), geo: Some(Geo { lat: 52.37, lng: 4.9 }), ..Default::default() }));
    let trip = a.create(g, None, ObjectBody::Event(Event { title: "Trip".into(), starts: at(2026, 11, 28, 0), ends: at(2026, 12, 2, 0), all_day: true, ..Default::default() }));
    let oma = a.create(g, None, ObjectBody::Event(Event { title: "Oma".into(), starts: at(1950, 11, 30, 0), ends: at(1950, 12, 1, 0), all_day: true, yearly: true, ..Default::default() }));
    let anna = a.create(g, None, ObjectBody::MemberProfile(MemberProfile { display_name: "Anna".into(), birthday: Some(Birthday { month: 11, day: 5, year: Some(1990) }), ..Default::default() }));
    let bob = b.create(g, None, ObjectBody::MemberProfile(MemberProfile { display_name: "Bob".into(), birthday: Some(Birthday { month: 2, day: 29, year: None }), ..Default::default() }));
    b.sync();
    a.sync();
    b.sync();

    // November 2026 as a reader in Amsterdam sees it (UTC+1).
    let november = |d: &Device| block_on(d.core.calendar(g, "2026-11-01".into(), "2026-11-30".into(), at(2026, 10, 31, 23), at(2026, 11, 30, 23))).unwrap();
    let found = november(&a);
    assert_eq!(found, november(&b), "one calendar for every device");
    assert_eq!(found.iter().map(|e| (e.kind, e.title.as_str(), e.first_day.as_str(), e.last_day.as_str())).collect::<Vec<_>>(), vec![
        (CalendarKind::Birthday, "Anna", "2026-11-05", "2026-11-05"),
        (CalendarKind::Event, "Dinner", "2026-11-20", "2026-11-20"),
        (CalendarKind::Event, "Trip", "2026-11-28", "2026-12-01"),
        (CalendarKind::Event, "Oma", "2026-11-30", "2026-11-30"),
    ]);
    assert_eq!((found[0].key.clone(), found[0].object_id, found[0].user_id, found[0].years, found[0].all_day, found[0].yearly), (format!("{anna}@2026"), anna, Some(ANNA), Some(36), true, true));
    assert_eq!((found[1].key.clone(), found[1].starts_ms, found[1].ends_ms, found[1].all_day, found[1].location.as_str(), found[1].geo.clone()), (dinner.to_string(), at(2026, 11, 20, 18), at(2026, 11, 20, 22), false, "Home", Some(Geo { lat: 52.37, lng: 4.9 })));
    assert_eq!((found[2].key.clone(), found[2].all_day, found[2].yearly, found[2].years), (trip.to_string(), true, false, None));
    assert_eq!((found[3].key.clone(), found[3].years), (format!("{oma}@2026"), Some(76)));

    // Bob's 29 February: the 28th in a year without one, the 29th in a leap year.
    let february = |year: i64, last: u32| block_on(a.core.calendar(g, format!("{year}-02-01"), format!("{year}-02-{last}"), at(year, 2, 1, 0), at(year, 3, 1, 0))).unwrap();
    assert_eq!(february(2027, 28).iter().map(|e| (e.object_id, e.first_day.clone(), e.years)).collect::<Vec<_>>(), vec![(bob, "2027-02-28".to_owned(), None)]);
    assert_eq!(february(2028, 29)[0].first_day, "2028-02-29");

    // An all-day entry is its days: a reader west of UTC showing 27 November
    // does not get the trip that starts on the 28th, though their day runs
    // into the 28th in UTC.
    let west = block_on(a.core.calendar(g, "2026-11-27".into(), "2026-11-27".into(), at(2026, 11, 27, 8), at(2026, 11, 28, 8))).unwrap();
    assert!(west.is_empty(), "{west:?}");

    // What is no range is refused.
    for (first, last, from, to) in [("2026-11-31", "2026-12-01", 0, 1), ("2026-11-02", "2026-11-01", at(2026, 11, 1, 0), at(2026, 11, 2, 0)), ("2026-11-01", "2026-11-30", 0, at(2026, 11, 30, 0)), ("2026-11-01", "2026-11-30", at(2026, 11, 1, 0), i64::MAX)] {
        assert!(matches!(block_on(a.core.calendar(g, first.into(), last.into(), from, to)), Err(CoreError::Invalid { .. })), "{first} {last}");
    }

    // An edit moves the entry on both; a delete takes it away.
    a.edit(g, dinner, ObjectBody::Event(Event { title: "Dinner".into(), starts: at(2026, 12, 20, 18), ends: at(2026, 12, 20, 22), ..Default::default() }));
    block_on(a.core.delete_object(g, oma)).unwrap();
    a.sync();
    b.sync();
    assert_eq!(november(&b).iter().map(|e| e.title.as_str()).collect::<Vec<_>>(), vec!["Anna", "Trip"]);
    assert_eq!(b.user, BOB);
}

// ---- F72: balances ----

fn expense(amount: i64, paid_by: Uuid, split: Split, participants: &[(Uuid, i64)], description: &str) -> ObjectBody {
    ObjectBody::Expense(Expense { amount, currency: "EUR".into(), paid_by, participants: participants.iter().map(|(user_id, share)| Participant { user_id: *user_id, share: *share }).collect(), split, description: description.into(), ..Default::default() })
}

#[test]
fn f72_balances_per_pool_settle_up_and_archivable() {
    let (_server, a, b, g) = two_in_a_group();
    let general = a.core.general_pool_id(g);
    block_on(a.core.create_object_with_id(g, general, None, ObjectBody::ExpensePool(ExpensePool { title: "General".into(), archived: false }))).unwrap();
    let ski = a.create(g, None, ObjectBody::ExpensePool(ExpensePool { title: "Ski".into(), archived: false }));
    a.sync();
    b.sync();
    // Ski: Anna pays 100.01 for both, equal; Bob pays 30.00 by weights 1:2
    // (Anna, Bob); Anna pays 12.50 with exact shares. The general pool:
    // Bob pays 9.99 for both.
    let lift = a.create(g, Some(ski), expense(10_001, ANNA, Split::Equal, &[(ANNA, 0), (BOB, 0)], "lift"));
    let lunch = b.create(g, Some(ski), expense(3_000, BOB, Split::Weights, &[(ANNA, 1), (BOB, 2)], "lunch"));
    let taxi = a.create(g, Some(ski), expense(1_250, ANNA, Split::Exact, &[(ANNA, 250), (BOB, 1_000)], "taxi"));
    b.create(g, Some(general), expense(999, BOB, Split::Equal, &[(ANNA, 0), (BOB, 0)], "coffee"));
    a.sync();
    b.sync();
    a.sync();

    // The odd cent of the lift goes to the lower user id: Bob's.
    assert!(BOB < ANNA);
    let share = |user_id, amount| ExpenseShare { user_id, amount };
    assert_eq!(block_on(b.core.expense_shares(g, lift)), vec![share(ANNA, 5_000), share(BOB, 5_001)]);
    assert_eq!(block_on(a.core.expense_shares(g, lunch)), vec![share(ANNA, 1_000), share(BOB, 2_000)]);
    assert_eq!(block_on(a.core.expense_shares(g, taxi)), vec![share(ANNA, 250), share(BOB, 1_000)]);
    assert!(block_on(a.core.expense_shares(g, ski)).is_empty(), "a pool is not an expense");
    let ObjectBody::Expense(form) = expense(1_000, ANNA, Split::Equal, &[(ANNA, 0), (BOB, 0), (Uuid::from_u128(1), 0)], "a form") else { unreachable!() };
    assert_eq!(crate::money::split_expense(form.clone()).iter().map(|s| s.amount).collect::<Vec<_>>(), vec![333, 333, 334]);
    assert!(crate::money::split_expense(Expense { participants: Vec::new(), ..form }).is_empty());

    let pools = block_on(a.core.pool_balances(g));
    assert_eq!(pools, block_on(b.core.pool_balances(g)), "one answer for every device");
    assert_eq!(pools.iter().map(|p| (p.title.as_str(), p.general, p.expenses, p.settled, p.archivable)).collect::<Vec<_>>(), vec![("General", true, 1, false, false), ("Ski", false, 3, false, false)]);
    let found = block_on(b.core.balances(g, ski)).unwrap();
    assert_eq!(found, pools[1]);
    assert_eq!(found.currencies.len(), 1);
    let eur = &found.currencies[0];
    assert_eq!((eur.currency.as_str(), eur.total), ("EUR", 14_251));
    // Anna paid 112.51 and bears 62.50; Bob paid 30.00 and bears 80.01.
    assert_eq!(eur.balances, vec![
        Balance { user_id: BOB, paid: 3_000, share: 8_001, sent: 0, received: 0, net: -5_001 },
        Balance { user_id: ANNA, paid: 11_251, share: 6_250, sent: 0, received: 0, net: 5_001 },
    ]);
    assert_eq!(eur.settle_up, vec![Transfer { from: BOB, to: ANNA, amount: 5_001 }]);
    assert_eq!(pools[0].currencies[0].settle_up, vec![Transfer { from: ANNA, to: BOB, amount: 499 }], "pools are settled apart, and Bob bears the odd cent of the coffee");
    assert_eq!(block_on(a.core.balances(g, lift)), None);

    // Bob records the payment it names: settled on both, and Ski may be
    // archived; the general pool never.
    let transfer = eur.settle_up[0].clone();
    b.create(g, Some(ski), ObjectBody::Settlement(Settlement { from: transfer.from, to: transfer.to, amount: transfer.amount, currency: "EUR".into(), date: 0 }));
    a.create(g, Some(general), ObjectBody::Settlement(Settlement { from: ANNA, to: BOB, amount: 499, currency: "EUR".into(), date: 0 }));
    b.sync();
    a.sync();
    b.sync();
    for device in [&a, &b] {
        let pools = block_on(device.core.pool_balances(g));
        assert_eq!(pools.iter().map(|p| (p.settlements, p.settled, p.archivable)).collect::<Vec<_>>(), vec![(1, true, false), (1, true, true)]);
        assert!(pools.iter().all(|p| p.currencies[0].settle_up.is_empty() && p.currencies[0].balances.iter().all(|b| b.net == 0)));
    }
    // Archived, it is not offered again and goes last; a new expense in it
    // opens it up.
    a.edit(g, ski, ObjectBody::ExpensePool(ExpensePool { title: "Ski".into(), archived: true }));
    let hut = a.create(g, None, ObjectBody::ExpensePool(ExpensePool { title: "Hut".into(), archived: false }));
    a.create(g, Some(ski), expense(100, ANNA, Split::Equal, &[(BOB, 0)], "late"));
    a.sync();
    b.sync();
    let pools = block_on(b.core.pool_balances(g));
    assert_eq!(pools.iter().map(|p| (p.pool_id, p.archived, p.settled, p.archivable)).collect::<Vec<_>>(), vec![(general, false, true, false), (hut, false, true, false), (ski, true, false, false)]);
}

// ---- F73: poll tallies ----

fn answers(given: &[(Uuid, AnswerKind)]) -> ObjectBody {
    ObjectBody::Vote(Vote { answers: given.iter().map(|(option_id, answer)| Answer { option_id: *option_id, answer: *answer }).collect() })
}

#[test]
fn f73_poll_tallies_for_a_choice_and_for_dates() {
    let (_server, a, b, g) = two_in_a_group();
    let (pizza, sushi, fri, sat, sun) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3), Uuid::from_u128(4), Uuid::from_u128(5));
    let option = |id, text: &str, slot, pos| PollOption { id, text: text.into(), slot, pos };
    let food = a.create(g, None, ObjectBody::Poll(Poll { question: "What do we eat?".into(), kind: PollKind::Choice, options: vec![option(sushi, "Sushi", None, 2.0), option(pizza, "Pizza", None, 1.0)], multi: false, closes_at: Some(NOON + HOUR_MS) }));
    let when = a.create(g, None, ObjectBody::Poll(Poll { question: "When?".into(), kind: PollKind::Dates, options: vec![option(fri, "", Some(at(2026, 11, 6, 19)), 1.0), option(sat, "", Some(at(2026, 11, 7, 19)), 2.0), option(sun, "", Some(at(2026, 11, 8, 19)), 3.0)], multi: true, closes_at: None }));
    a.sync();
    b.sync();
    let empty = block_on(b.core.poll_tally(g, food)).unwrap();
    assert_eq!((empty.voters, empty.voted, empty.leading.len(), empty.options.iter().map(|o| o.text.as_str()).collect::<Vec<_>>()), (0, false, 0, vec!["Pizza", "Sushi"]));

    a.create(g, Some(food), answers(&[(pizza, AnswerKind::Yes)]));
    b.create(g, Some(food), answers(&[(sushi, AnswerKind::Yes)]));
    a.create(g, Some(when), answers(&[(fri, AnswerKind::Yes), (sat, AnswerKind::Yes), (sun, AnswerKind::No)]));
    b.create(g, Some(when), answers(&[(fri, AnswerKind::Maybe), (sat, AnswerKind::Yes)]));
    a.sync();
    b.sync();
    a.sync();

    let (on_a, on_b) = (block_on(a.core.poll_tally(g, food)).unwrap(), block_on(b.core.poll_tally(g, food)).unwrap());
    let counts = |t: &crate::polls::PollTally| t.options.iter().map(|o| (o.option_id, o.yes, o.maybe, o.no)).collect::<Vec<_>>();
    assert_eq!(counts(&on_a), vec![(pizza, 1, 0, 1), (sushi, 1, 0, 1)]);
    assert_eq!(counts(&on_a), counts(&on_b), "one tally for every device");
    assert_eq!((on_a.voters, on_a.voted, on_a.kind, on_a.multi, on_a.closed), (2, true, PollKind::Choice, false, false));
    assert_eq!(on_a.leading, vec![pizza, sushi], "a tie names both");
    // One's own answer is one's own.
    assert_eq!(on_a.options.iter().map(|o| o.mine).collect::<Vec<_>>(), vec![Some(AnswerKind::Yes), Some(AnswerKind::No)]);
    assert_eq!(on_b.options.iter().map(|o| o.mine).collect::<Vec<_>>(), vec![Some(AnswerKind::No), Some(AnswerKind::Yes)]);
    assert_eq!(on_a.options[0].yes_voters, vec![ANNA]);

    let dates = block_on(b.core.poll_tally(g, when)).unwrap();
    assert_eq!(counts(&dates), vec![(fri, 1, 1, 0), (sat, 2, 0, 0), (sun, 0, 0, 2)]);
    assert_eq!((dates.kind, dates.leading.clone(), dates.options[0].slot), (PollKind::Dates, vec![sat], Some(at(2026, 11, 6, 19))));
    assert_eq!(dates.options[0].maybe_voters, vec![BOB]);

    // Voting again changes the vote and adds none.
    b.create(g, Some(food), answers(&[(pizza, AnswerKind::Yes)]));
    b.sync();
    a.sync();
    let after = block_on(a.core.poll_tally(g, food)).unwrap();
    assert_eq!((counts(&after), after.voters, after.leading.clone()), (vec![(pizza, 2, 0, 0), (sushi, 0, 0, 2)], 2, vec![pizza]));
    assert_eq!(after.options[0].yes_voters, vec![BOB, ANNA]);

    // Closed is the device's clock against `closes_at`.
    a.clock.advance(HOUR_MS);
    assert!(block_on(a.core.poll_tally(g, food)).unwrap().closed);
    assert!(!block_on(b.core.poll_tally(g, food)).unwrap().closed);
    assert_eq!(block_on(a.core.poll_tally(g, Uuid::from_u128(99))), None);
}

// ---- F74: unread counts ----

fn unread_in(u: &GroupUnread) -> Vec<(GroupSection, u32)> {
    assert_eq!(u.total, u.sections.iter().map(|s| s.count).sum::<u32>());
    u.sections.iter().filter(|s| s.count > 0).map(|s| (s.section, s.count)).collect()
}

#[test]
fn f74_unread_counts_follow_this_devices_own_markers() {
    let (server, a, b, g) = two_in_a_group();
    let unread = |d: &Device| unread_in(&block_on(d.core.unread(g)));
    // What a device caught up on when it joined is history, not news.
    assert_eq!((unread(&a), unread(&b)), (vec![], vec![]));

    let post = a.create(g, None, ObjectBody::Post(Post { text: "hello".into() }));
    a.create(g, None, ObjectBody::Message(Message { text: "one".into(), reply_to: None }));
    a.create(g, None, ObjectBody::Message(Message { text: "two".into(), reply_to: None }));
    assert_eq!(unread(&a), vec![], "one's own pending writes are not news");
    a.sync();
    b.sync();
    assert_eq!(unread(&a), vec![], "nor once the server has them");
    assert_eq!(unread(&b), vec![(GroupSection::Timeline, 1), (GroupSection::Chat, 2)]);
    assert_eq!(block_on(b.core.unread_counts()), vec![block_on(b.core.unread(g))]);

    // A marker is per section, and kept: the same after a restart.
    block_on(b.core.mark_seen(g, Some(GroupSection::Chat)));
    assert_eq!(unread(&b), vec![(GroupSection::Timeline, 1)]);
    assert_eq!(unread_in(&block_on(b.reopened(&server).unread(g))), vec![(GroupSection::Timeline, 1)]);
    block_on(b.core.mark_seen(g, None));
    assert_eq!(unread(&b), vec![]);

    // A comment under the post is Timeline; a reaction is not news.
    a.create(g, Some(post), ObjectBody::Comment(Comment { text: "and more".into() }));
    a.create(g, Some(post), ObjectBody::Reaction(Reaction { emoji: "+1".into() }));
    a.sync();
    b.sync();
    assert_eq!(unread(&b), vec![(GroupSection::Timeline, 1)]);
    block_on(b.core.mark_seen(g, Some(GroupSection::Timeline)));

    // Bob makes a list with an item; Anna ticks it. To Anna the list and the
    // item are news until she looks, and her own tick is not; to Bob his item
    // changed by someone else is.
    let list = b.create(g, None, ObjectBody::TodoList(TodoList { title: "Shop".into() }));
    let item = b.create(g, Some(list), ObjectBody::TodoItem(TodoItem { text: "milk".into(), ..Default::default() }));
    b.sync();
    a.sync();
    assert_eq!(unread(&a), vec![(GroupSection::Lists, 2)]);
    block_on(a.core.mark_seen(g, Some(GroupSection::Lists)));
    a.clock.advance(60_000);
    a.edit(g, item, ObjectBody::TodoItem(TodoItem { text: "milk".into(), done: true, ..Default::default() }));
    a.sync();
    assert_eq!(unread(&a), vec![], "her own tick, accepted by the server");
    b.sync();
    assert_eq!(unread(&b), vec![(GroupSection::Lists, 1)]);
    // Bob unticks it on his phone: his own write again, and on Anna's it is
    // someone's edit of an item that is not hers.
    b.clock.advance(120_000);
    b.edit(g, item, ObjectBody::TodoItem(TodoItem { text: "milk".into(), done: false, ..Default::default() }));
    b.sync();
    assert_eq!(unread(&b), vec![]);
    a.sync();
    assert_eq!(unread(&a), vec![(GroupSection::Lists, 1)]);

    // Anna's second phone: its markers are its own. What it catches up on is
    // seen; what comes after is not, whatever her first phone has looked at.
    let a2 = Device::new(&server, 3, ANNA, NOON + HOUR_MS);
    a2.sync();
    block_on(a.core.approve_pairing(block_on(a2.core.pairing_code()))).unwrap();
    a2.sync();
    assert_eq!(unread_in(&block_on(a2.core.unread(g))), vec![]);
    b.create(g, None, ObjectBody::Venue(Venue { name: "Bar".into(), ..Default::default() }));
    b.sync();
    a.sync();
    a2.sync();
    assert_eq!(unread_in(&block_on(a2.core.unread(g))), vec![(GroupSection::Places, 1)]);
    assert_eq!(unread(&a), vec![(GroupSection::Lists, 1), (GroupSection::Places, 1)]);
    block_on(a.core.mark_seen(g, None));
    assert_eq!(unread_in(&block_on(a2.core.unread(g))), vec![(GroupSection::Places, 1)], "seen on one device is not seen on another");

    // A group the device does not hold has nothing unread, and marking it is nothing.
    let elsewhere = Uuid::from_u128(77);
    block_on(a.core.mark_seen(elsewhere, None));
    assert_eq!(block_on(a.core.unread(elsewhere)), GroupUnread::none(elsewhere));
    // Leaving forgets the markers with the group.
    block_on(b.core.leave_group(g)).unwrap();
    assert!(block_on(b.core.unread_counts()).is_empty());
    assert!(b.storage.keys("u/".to_owned()).is_empty());
}

// ---- F75: message retention ----

#[test]
fn f75_the_first_device_to_notice_an_old_message_deletes_it_with_its_children() {
    let (server, a, b, g) = two_in_a_group();
    let advance = |ms: i64| {
        a.clock.advance(ms);
        b.clock.advance(ms);
    };
    let message = |text: &str| ObjectBody::Message(Message { text: text.into(), reply_to: None });
    let held = |d: &Device, id: Uuid| block_on(d.core.read_object(g, id)).is_some();

    // An old message with a photo, a comment and a thread; a post beside it.
    let old = a.create(g, None, message("old"));
    let picture = a.create(g, Some(old), photo());
    block_on(a.core.upload_file(g, picture, "full".into(), vec![1; 32])).unwrap();
    let post = a.create(g, None, ObjectBody::Post(Post { text: "a post stays".into() }));
    a.sync();
    b.sync();
    let comment = b.create(g, Some(old), ObjectBody::Comment(Comment { text: "ha".into() }));
    // Seven months on: a reply in the thread, and a newer message.
    advance(210 * DAY_MS);
    let reply = b.create(g, Some(old), message("a late reply"));
    let newer = b.create(g, None, message("newer"));
    b.sync();
    a.sync();
    assert!(a.sync().retention_swept.is_empty() && b.sync().retention_swept.is_empty(), "nothing is twelve months old yet");

    // A day short of twelve months after the old message: still nothing. A
    // day past it: the first device to sync deletes it, in that sync, with
    // what hangs under it, the late reply included.
    advance(154 * DAY_MS);
    assert!(b.sync().retention_swept.is_empty());
    advance(2 * DAY_MS);
    let report = b.sync();
    assert_eq!(report.retention_swept, vec![RetentionSweep { group_id: g, messages: 2 }], "{report:?}");
    assert!(report.changed.contains(&g));
    for id in [old, picture, comment, reply] {
        assert!(!held(&b, id));
    }
    assert!(held(&b, newer) && held(&b, post));
    assert!(block_on(b.core.list_objects(g)).iter().all(|o| !o.pending), "the tombstones went in the same sync");
    assert!(!server.bucket_has(&blob_key(g, picture, "full")), "the photo's file went with its tombstone");
    // The other device finds it done.
    let report = a.sync();
    assert!(report.retention_swept.is_empty() && report.changed.contains(&g), "{report:?}");
    for id in [old, picture, comment, reply] {
        assert!(!held(&a, id));
    }
    assert!(held(&a, newer) && held(&a, post));
    assert!(b.sync().retention_swept.is_empty(), "once");

    // The setting is the group profile's: 0 is never, and a shorter time
    // takes what is older than that. A viewer deletes nothing.
    let profile = a.core.group_profile_id(g);
    a.edit(g, profile, ObjectBody::GroupProfile(GroupProfile { name: "Us".into(), message_retention_months: Some(0), ..Default::default() }));
    a.sync();
    advance(3_000 * DAY_MS);
    assert!(b.sync().retention_swept.is_empty() && a.sync().retention_swept.is_empty());
    assert!(held(&a, newer));
    a.edit(g, profile, ObjectBody::GroupProfile(GroupProfile { name: "Us".into(), message_retention_months: Some(1), ..Default::default() }));
    let fresh = a.create(g, None, message("just now"));
    let report = a.sync();
    assert_eq!(report.retention_swept, vec![RetentionSweep { group_id: g, messages: 1 }], "{report:?}");
    b.sync();
    assert!(!held(&a, newer) && !held(&b, newer) && held(&a, fresh) && held(&b, fresh));
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    advance(40 * DAY_MS);
    let report = b.sync();
    assert!(report.retention_swept.is_empty() && held(&b, fresh), "a viewer writes nothing: {report:?}");
    assert!(block_on(b.core.list_objects(g)).iter().all(|o| !o.pending));
    assert_eq!(a.sync().retention_swept, vec![RetentionSweep { group_id: g, messages: 1 }]);
    b.sync();
    assert!(!held(&a, fresh) && !held(&b, fresh) && held(&a, post) && held(&b, post));
}

// ---- F76: export ----

/// A 1x1 PNG's first bytes are enough to be told a PNG.
const PNG: &[u8] = b"\x89PNG\r\n\x1a\n-not-really-an-image-";

#[test]
fn f76_the_export_is_an_archive_a_person_reads_without_the_app() {
    let (server, a, b, g) = two_in_a_group();
    let me = a.create(g, None, ObjectBody::MemberProfile(MemberProfile { display_name: "Anna <3".into(), avatar: PNG.to_vec(), birthday: Some(Birthday { month: 11, day: 5, year: Some(1990) }) }));
    b.create(g, None, ObjectBody::MemberProfile(MemberProfile { display_name: "Bob".into(), ..Default::default() }));
    let post = a.create(g, None, ObjectBody::Post(Post { text: "Hello & <welcome>".into() }));
    let picture = a.create(g, Some(post), ObjectBody::Photo(Photo { width: 4, height: 3, caption: "the view".into(), thumbnail: vec![0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3], ..Default::default() }));
    let file = block_on(a.core.upload_file(g, picture, "full".into(), vec![9; 64])).unwrap();
    a.edit(g, picture, ObjectBody::Photo(Photo { width: 4, height: 3, caption: "the view".into(), thumbnail: vec![0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3], full: Some(file.clone()), ..Default::default() }));
    a.create(g, None, ObjectBody::Message(Message { text: "a message".into(), reply_to: None }));
    let note = a.create(g, None, ObjectBody::Note(Note { title: "Packing".into() }));
    block_on(a.core.save_note(g, note, "socks\npassport\n".into())).unwrap();
    let list = a.create(g, None, ObjectBody::TodoList(TodoList { title: "Shop".into() }));
    a.create(g, Some(list), ObjectBody::TodoItem(TodoItem { text: "milk".into(), done: true, pos: 2.0, ..Default::default() }));
    a.create(g, Some(list), ObjectBody::TodoItem(TodoItem { text: "eggs".into(), pos: 1.0, ..Default::default() }));
    a.create(g, None, ObjectBody::Event(Event { title: "Dinner".into(), starts: at(2026, 11, 20, 18), ends: at(2026, 11, 20, 22), ..Default::default() }));
    let poll = a.create(g, None, ObjectBody::Poll(Poll { question: "Pizza?".into(), options: vec![PollOption { id: Uuid::from_u128(1), text: "Yes".into(), slot: None, pos: 1.0 }], ..Default::default() }));
    let pool = a.create(g, None, ObjectBody::ExpensePool(ExpensePool { title: "Ski".into(), archived: false }));
    a.create(g, Some(pool), expense(10_001, ANNA, Split::Equal, &[(ANNA, 0), (BOB, 0)], "lift"));
    a.create(g, None, ObjectBody::Venue(Venue { name: "Café".into(), category: VenueCategory::Bar, url: "https://cafe.example/".into(), ..Default::default() }));
    b.sync();
    a.sync();
    b.sync();
    b.create(g, Some(post), ObjectBody::Comment(Comment { text: "nice".into() }));
    b.create(g, Some(poll), answers(&[(Uuid::from_u128(1), AnswerKind::Yes)]));
    b.sync();
    a.sync();

    // Offline: the export asks the server nothing.
    server.set_outage(true);
    let bundle = block_on(a.core.export_group(g)).unwrap();
    assert_eq!((bundle.file_name.as_str(), bundle.mime_type.as_str(), bundle.groups), ("deappje-us-2026-11-05.zip", "application/zip", 1));
    let files: std::collections::BTreeMap<String, Vec<u8>> = crate::zip::read_stored(&bundle.bytes).expect("a ZIP archive").into_iter().collect();
    let dir = format!("us-{}", &g.simple().to_string()[..8]);
    let text = |name: &str| String::from_utf8(files.get(name).unwrap_or_else(|| panic!("{name} in {:?}", files.keys().collect::<Vec<_>>())).clone()).unwrap();
    assert!(text("README.txt").contains("Open index.html in any browser"));
    assert!(text("index.html").contains(&format!(r#"<a href="{dir}/index.html">Us</a>"#)));

    // The page: every section a person would look for, names for ids,
    // text escaped, images by path.
    let page = text(&format!("{dir}/index.html"));
    for needle in [
        "<h1>Us</h1>", "<h2>Members</h2>", "<h2>Timeline</h2>", "<h2>Chat</h2>", "<h2>Lists</h2>", "<h2>Notes</h2>", "<h2>Calendar</h2>", "<h2>Polls</h2>", "<h2>Money</h2>", "<h2>Places</h2>",
        "Anna &lt;3", "birthday 11-05 (1990)", "Hello &amp; &lt;welcome&gt;", "the view", "<b>Bob</b>", "nice", "a message", "socks\npassport", "☐ eggs</li><li>☑ milk", "2026-11-20 18:00 UTC to 2026-11-20 22:00 UTC", "Pizza?", "Yes: yes 1 (Bob)", "<td>2026-11-05</td><td>lift</td><td>100.01 EUR</td>", "Anna &lt;3 50.00 EUR, Bob 50.01 EUR", "To settle: Bob pays Anna &lt;3 50.01 EUR", "Café", r#"<a href="https://cafe.example/">"#,
    ] {
        assert!(page.contains(needle), "{needle} in the page");
    }
    assert!(page.contains(&format!(r#"src="media/{picture}.jpg""#)) && page.contains(&format!(r#"src="media/{me}.png""#)));
    assert!(!page.contains("<welcome>"), "nothing a member wrote is markup");
    assert_eq!(files.get(&format!("{dir}/media/{picture}.jpg")), Some(&vec![0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]));
    assert_eq!(files.get(&format!("{dir}/media/{me}.png")).map(Vec::as_slice), Some(PNG));

    // data.json: every object the device holds but the invite's secret,
    // typed, bytes as a path or hexadecimal, the note's text.
    let data: serde_json::Value = serde_json::from_str(&text(&format!("{dir}/data.json"))).unwrap();
    assert_eq!((data["format"].as_str(), data["version"].as_u64(), data["exported_at"].as_str()), (Some("deappje-export"), Some(1), Some("2026-11-05T12:00:00Z")));
    assert_eq!((data["exported_by"].as_str(), data["group"]["name"].as_str()), (Some(ANNA.to_string().as_str()), Some("Us")));
    let objects = data["objects"].as_array().unwrap();
    let held = block_on(a.core.list_objects(g));
    assert_eq!(objects.len(), held.iter().filter(|o| !matches!(o.body, ObjectBody::InviteSecret(_))).count());
    assert_eq!(objects.len() as u32, bundle.objects);
    assert!(held.iter().any(|o| matches!(o.body, ObjectBody::InviteSecret(_))) && objects.iter().all(|o| o["type"] != "invite_secret"));
    let of = |id: Uuid| objects.iter().find(|o| o["id"] == id.to_string()).unwrap_or_else(|| panic!("{id} in data.json"));
    let photo_json = of(picture);
    assert_eq!((photo_json["type"].as_str(), photo_json["parent_id"].as_str(), photo_json["author"].as_str()), (Some("photo"), Some(post.to_string().as_str()), Some(ANNA.to_string().as_str())));
    assert_eq!(photo_json["fields"]["thumbnail"], format!("media/{picture}.jpg"));
    assert_eq!(photo_json["fields"]["full"]["content_key"].as_str().map(str::len), Some(64), "hexadecimal");
    assert_eq!(photo_json["fields"]["full"]["sha256"].as_str(), Some(file.sha256.iter().map(|b| format!("{b:02x}")).collect::<String>().as_str()));
    assert_eq!(of(post)["fields"]["text"], "Hello & <welcome>");
    assert_eq!((of(post)["authored_at"].as_str(), of(post)["authored_at_ms"].as_i64(), of(post)["parent_id"].is_null()), (Some("2026-11-05T12:00:00Z"), Some(NOON), true));
    assert_eq!(of(me)["fields"]["birthday"]["year"], 1990);
    assert_eq!(data["notes"][note.to_string()], "socks\npassport\n");
    assert!(objects.iter().any(|o| o["type"] == "note_update" && o["fields"]["update"].is_string()));

    // The same on the other device, apart from who exported.
    let other: std::collections::BTreeMap<String, Vec<u8>> = crate::zip::read_stored(&block_on(b.core.export_group(g)).unwrap().bytes).unwrap().into_iter().collect();
    let other_data: serde_json::Value = serde_json::from_slice(&other[&format!("{dir}/data.json")]).unwrap();
    assert_eq!(other_data["objects"], data["objects"]);
    assert_eq!(other_data["exported_by"].as_str(), Some(BOB.to_string().as_str()));
    server.set_outage(false);

    // Everything: every group the device holds a key of, a subgroup named
    // under its parent; a group it holds nothing of is refused.
    let sub = block_on(a.core.create_group(Some(g))).unwrap();
    a.create(sub, None, ObjectBody::GroupProfile(GroupProfile { name: "Side chat".into(), kind: GroupKind::Chat, ..Default::default() }));
    a.sync();
    let all = block_on(a.core.export_all());
    // To look at one: run the test with DEAPPJE_EXPORT_DUMP=<path>.zip.
    if let Ok(path) = std::env::var("DEAPPJE_EXPORT_DUMP") {
        std::fs::write(path, &all.bytes).unwrap();
    }
    assert_eq!((all.file_name.as_str(), all.groups, all.objects), ("deappje-export-2026-11-05.zip", 2, bundle.objects + 1));
    let files: std::collections::BTreeMap<String, Vec<u8>> = crate::zip::read_stored(&all.bytes).unwrap().into_iter().collect();
    let sub_dir = format!("side-chat-{}", &sub.simple().to_string()[..8]);
    assert!(files.contains_key(&format!("{sub_dir}/data.json")) && files.contains_key(&format!("{dir}/data.json")));
    assert!(String::from_utf8_lossy(&files["index.html"]).contains("Side chat</a> <small>in Us</small>"));
    assert_eq!(block_on(b.core.export_all()).groups, 1, "Bob is not in the subgroup");
    assert!(matches!(block_on(b.core.export_group(sub)), Err(CoreError::NoKey { .. })));
}

// ---- F77: pairing by scan ----

#[test]
fn f77_a_scan_approves_the_requests_whose_key_hashes_to_the_code() {
    let server = Arc::new(ModelServer::new(ORIGIN, [9; 32]));
    let a = Device::new(&server, 1, ANNA, NOON);
    let g = block_on(a.core.create_group(None)).unwrap();
    let g2 = block_on(a.core.create_group(None)).unwrap();
    let post = a.create(g, None, ObjectBody::Post(Post { text: "hello".into() }));
    a.sync();

    // Anna's new phone: signed in, registered, and at its first sync it asks
    // for the keys of both her groups. Its QR says who it is.
    let a2 = Device::new(&server, 2, ANNA, NOON);
    let code = block_on(a2.core.pairing_code());
    let device = block_on(a2.core.device_id());
    assert!(code.starts_with(&format!("deappje://pair/{device}/")), "{code}");
    assert_eq!(code.len(), "deappje://pair/".len() + 36 + 1 + 64 + 1 + 64, "the device, the hash of its key, its secret: {code}");
    assert_eq!(block_on(a2.core.pairing_code()), code, "the same at every call");
    assert_eq!(block_on(a2.reopened(&server).pairing_code()), code, "and after a restart");
    assert_ne!(block_on(a.core.pairing_code()).rsplit('/').next(), code.rsplit('/').next(), "a secret of each device's own");
    assert_eq!(block_on(a.core.approve_pairing(code.clone())), Err(PairingError::NoRequest { device_id: device }), "it has not asked yet");
    a2.sync();

    // One scan approves both, and names them.
    let approved = block_on(a.core.approve_pairing(format!(" {code}\n"))).unwrap();
    let mut groups: Vec<Uuid> = approved.iter().map(|r| r.group_id).collect();
    groups.sort();
    let mut expected = vec![g, g2];
    expected.sort();
    assert_eq!(groups, expected);
    assert!(approved.iter().all(|r| r.device_id == device && r.user_id == ANNA && r.fingerprint == block_on(a2.core.fingerprint()) && r.invite_verified.is_none()));
    assert!(block_on(a.core.pending_key_requests()).unwrap().is_empty());
    // What was wrapped is bound to the secret the code carried: the phone
    // opens it, and a phone that showed another code would not.
    for wrap in server.devices.wraps_for(device) {
        assert_eq!(crate::keyring::WrapForm::of(&wrap.wrapped), Some(crate::keyring::WrapForm::Bound(crate::keyring::Binding::Pairing)));
    }
    let report = a2.sync();
    assert_eq!(report.keys_received.len(), 2, "{report:?}");
    a.sync();
    a2.sync();
    assert!(block_on(a2.core.read_object(g, post)).is_some());
    assert_eq!(block_on(a.core.approve_pairing(code.clone())), Err(PairingError::NoRequest { device_id: device }), "nothing is left to approve");

    // What is no code approves nothing.
    for text in ["", "hello", "https://app.example/join/abc#def", &code[..code.len() - 2], &code[..code.len() - 65]] {
        assert_eq!(block_on(a.core.approve_pairing(text.to_owned())), Err(PairingError::NotACode), "{text}");
    }

    // A hostile server offers another key under a third phone's id: the scan
    // sees that it is not the key the phone showed, and nothing is wrapped.
    let a3 = Device::new(&server, 3, ANNA, NOON);
    a3.sync();
    let code3 = block_on(a3.core.pairing_code());
    let device3 = block_on(a3.core.device_id());
    let theirs = [0x42; 32];
    server.devices.swap_public_key(device3, theirs);
    assert_eq!(
        block_on(a.core.approve_pairing(code3.clone())),
        Err(PairingError::Mismatch { device_id: device3, shown: block_on(a3.core.fingerprint()), offered: crate::trust::fingerprint(&theirs) })
    );
    assert_eq!(block_on(a.core.pending_key_requests()).unwrap().len(), 2, "still pending");
    assert!(a3.sync().keys_received.is_empty());

    // A good code and no network: the approval failed, as an `api` failure.
    server.devices.swap_public_key(device3, a3.key.public_key_bytes().try_into().unwrap());
    server.set_outage(true);
    assert!(matches!(block_on(a.core.approve_pairing(code3.clone())), Err(PairingError::Failed { ref kind, code: Some(ref code), .. }) if kind == "api" && code == "unavailable"));
    server.set_outage(false);
    assert_eq!(block_on(a.core.approve_pairing(code3)).unwrap().len(), 2);
    assert_eq!(a3.sync().keys_received.len(), 2);
}

// ---- F78: devices; F79: deleting a group and an account ----

pub(super) fn api_code<T: std::fmt::Debug>(result: Result<T, CoreError>) -> String {
    match result {
        Err(CoreError::Api { code, .. }) => code,
        other => panic!("an api refusal, not {other:?}"),
    }
}

/// `device` asks for the keys of the groups it has none of, and `holder`
/// scans its pairing code, which approves every request of it.
pub(super) fn pair(holder: &Device, device: &Device) {
    device.sync();
    match block_on(holder.core.approve_pairing(block_on(device.core.pairing_code()))) {
        Ok(_) | Err(PairingError::NoRequest { .. }) => {}
        Err(e) => panic!("the scan approved nothing: {e:?}"),
    }
    device.sync();
    holder.sync();
    device.sync();
}

#[test]
fn f78_listing_and_removing_devices() {
    let (server, a, b, g) = two_in_a_group();
    let a2 = Device::new(&server, 3, ANNA, NOON);
    pair(&a, &a2);
    let (id_a, id_a2, id_b) = (block_on(a.core.device_id()), block_on(a2.core.device_id()), block_on(b.core.device_id()));

    // Every holder of the group's keys, with what its screen shows.
    let mut devices = block_on(a.core.list_devices(g)).unwrap();
    devices.sort_by_key(|d| [id_a, id_a2, id_b].iter().position(|id| *id == d.device_id));
    assert_eq!(devices.iter().map(|d| (d.device_id, d.user_id, d.this_device)).collect::<Vec<_>>(), vec![(id_a, ANNA, true), (id_a2, ANNA, false), (id_b, BOB, false)]);
    assert_eq!(devices.iter().map(|d| d.fingerprint.clone()).collect::<Vec<_>>(), [&a, &a2, &b].map(|d| block_on(d.core.fingerprint())).to_vec());
    assert_eq!(devices[0].platform, "ios");

    // Only its owner removes a device.
    assert_eq!(api_code(block_on(b.core.remove_device(id_a2))), "permission_denied");
    assert_eq!(api_code(block_on(a.core.remove_device(Uuid::from_u128(404)))), "not_found");

    // Anna's second phone is lost: she removes it, is told which groups it
    // held, and rotates them. It gets nothing that is written after.
    assert_eq!(block_on(a.core.remove_device(id_a2)).unwrap(), vec![g]);
    assert_eq!(block_on(a.core.list_devices(g)).unwrap().len(), 2);
    block_on(a.core.rotate_keys(g)).unwrap();
    let after = a.create(g, None, ObjectBody::Post(Post { text: "after".into() }));
    a.sync();
    b.sync();
    assert!(block_on(b.core.read_object(g, after)).is_some());
    assert!(block_on(a2.core.sync()).is_err(), "the server knows no such device");
    assert!(block_on(a2.core.read_object(g, after)).is_none());

    // A browser that is not remembered removes itself before it signs out:
    // it forgets every group and key, and comes back as a new device.
    let w = Device::new(&server, 4, ANNA, NOON);
    pair(&a, &w);
    let id_w = block_on(w.core.device_id());
    assert!(block_on(w.core.read_object(g, after)).is_some());
    assert_eq!(block_on(w.core.remove_device(id_w)).unwrap(), Vec::<Uuid>::new());
    assert!(block_on(w.core.list_objects(g)).is_empty());
    assert!(w.storage.keys("g/".to_owned()).is_empty() && w.storage.keys("k/".to_owned()).is_empty() && w.storage.keys("u/".to_owned()).is_empty());
    assert!(block_on(a.core.list_devices(g)).unwrap().iter().all(|d| d.device_id != id_w));
    block_on(w.core.logout()).unwrap();
    assert!(block_on(w.core.restore_session()).unwrap().is_none());
}

#[test]
fn f79_deleting_a_group_and_an_account() {
    let (server, a, b, g) = two_in_a_group();
    let carol = Uuid::from_u128(0xCA401);
    let c = Device::new(&server, 5, carol, NOON);

    // A subgroup, and Bob added to it without an invite: his phone asks for
    // its keys like for any group.
    let sub = block_on(a.core.create_group(Some(g))).unwrap();
    a.create(sub, None, ObjectBody::GroupProfile(GroupProfile { name: "Side".into(), ..Default::default() }));
    a.sync();
    assert_eq!(api_code(block_on(a.core.add_member(g, BOB, "member".into()))), "failed_precondition", "a group is joined by invite");
    assert_eq!(api_code(block_on(a.core.add_member(sub, carol, "member".into()))), "failed_precondition", "not in the parent");
    assert_eq!(api_code(block_on(a.core.add_member(sub, BOB, "admin".into()))), "invalid_argument");
    assert_eq!(api_code(block_on(b.core.add_member(sub, BOB, "member".into()))), "permission_denied");
    let membership = block_on(a.core.add_member(sub, BOB, "viewer".into())).unwrap();
    assert_eq!((membership.group_id, membership.user_id, membership.role.as_str()), (sub, BOB, "viewer"));
    assert_eq!(block_on(a.core.add_member(sub, BOB, "member".into())).unwrap().role, "viewer", "a member already: as they are");
    pair(&a, &b);
    assert_eq!(block_on(b.core.list_objects(sub)).len(), 1);

    // Only an admin deletes a group. Deleted, it and its subgroup are gone
    // for everyone: from the list, from the server, from the bucket, and
    // from this device at once.
    let picture = a.create(g, None, ObjectBody::Post(Post { text: "with a file".into() }));
    block_on(a.core.upload_file(g, picture, "file".into(), vec![1; 16])).unwrap();
    a.sync();
    b.sync();
    assert_eq!(api_code(block_on(b.core.delete_group(g))), "permission_denied");
    assert_eq!(api_code(block_on(a.core.delete_group(Uuid::from_u128(404)))), "not_found");
    block_on(a.core.delete_group(g)).unwrap();
    assert!(block_on(a.core.list_groups()).unwrap().is_empty());
    assert!(block_on(a.core.list_objects(g)).is_empty() && block_on(a.core.list_objects(sub)).is_empty());
    assert!(a.storage.keys("g/".to_owned()).is_empty() && a.storage.keys("k/".to_owned()).is_empty() && a.storage.keys("t/".to_owned()).is_empty());
    assert!(!server.bucket_has(&blob_key(g, picture, "file")));
    assert!(server.relay.log(g).is_empty() && server.devices.holders(g).is_empty() && server.devices.holders(sub).is_empty());
    // Bob's phone is told at its next sync, once, and keeps what it holds
    // until Bob drops it: a server's word deletes nothing on a device.
    let report = b.sync();
    let mut gone = report.groups_gone.clone();
    gone.sort_by_key(|g| g.group_id);
    let mut expected = vec![GoneGroup { group_id: g, deleted: true }, GoneGroup { group_id: sub, deleted: true }];
    expected.sort_by_key(|g| g.group_id);
    assert_eq!(gone, expected, "{report:?}");
    assert!(!block_on(b.core.list_objects(g)).is_empty() && block_on(b.core.export_all()).groups == 2);
    assert!(b.sync().groups_gone.is_empty(), "once");
    block_on(b.core.forget_group(g)).unwrap();
    block_on(b.core.forget_group(sub)).unwrap();
    assert!(block_on(b.core.list_objects(g)).is_empty() && b.storage.keys("g/".to_owned()).is_empty() && b.storage.keys("k/".to_owned()).is_empty());
    assert!(matches!(block_on(b.core.forget_group(g)), Err(CoreError::Forbidden { .. })), "nothing left to forget");

    // A group one was removed from is gone and not deleted; one that is
    // still the user's is not forgotten this way.
    let kept = block_on(a.core.create_group(None)).unwrap();
    a.create(kept, None, ObjectBody::GroupProfile(GroupProfile { name: "Kept".into(), ..Default::default() }));
    a.sync();
    join(&a, &b, kept);
    assert!(matches!(block_on(b.core.forget_group(kept)), Err(CoreError::Forbidden { .. })));
    block_on(a.core.remove_member(kept, BOB)).unwrap();
    let report = b.sync();
    assert_eq!(report.groups_gone, vec![GoneGroup { group_id: kept, deleted: false }], "{report:?}");
    assert!(!block_on(b.core.list_objects(kept)).is_empty());

    // Account deletion. Anna is the only admin of `kept` (Carol a member,
    // Bob back as a viewer), the only member of `alone`, and a plain member
    // of Carol's group.
    join(&a, &c, kept);
    join(&a, &b, kept);
    block_on(a.core.set_member_role(kept, BOB, "viewer".into())).unwrap();
    let alone = block_on(a.core.create_group(None)).unwrap();
    let carols = block_on(c.core.create_group(None)).unwrap();
    c.create(carols, None, ObjectBody::GroupProfile(GroupProfile { name: "Carol's".into(), ..Default::default() }));
    c.sync();
    join(&c, &a, carols);
    a.sync();
    let purge = block_on(a.core.delete_account()).unwrap();
    assert!(purge.starts_with("upr_"), "{purge}");
    // This device: signed out, nothing held.
    assert_eq!(block_on(a.core.user_id()), None);
    assert!(block_on(a.core.restore_session()).unwrap().is_none());
    assert!(a.secrets.get_secret(SECRET_SESSION_TOKEN.to_owned()).is_none());
    assert!(a.storage.keys("g/".to_owned()).is_empty() && a.storage.keys("k/".to_owned()).is_empty());
    assert!(matches!(block_on(a.core.create_object(kept, None, ObjectBody::Post(Post { text: "no".into() }))), Err(CoreError::NotSignedIn)));
    // The server: the earliest member is the admin now, the group she was
    // alone in is gone, she is in nobody's list, her device holds no key.
    let mut members = block_on(c.core.list_members(kept)).unwrap();
    members.sort_by_key(|m| m.user_id);
    assert_eq!(members.iter().map(|m| (m.user_id, m.role.as_str())).collect::<Vec<_>>(), vec![(BOB, "viewer"), (carol, "admin")]);
    assert_eq!(block_on(c.core.list_members(carols)).unwrap().iter().map(|m| m.user_id).collect::<Vec<_>>(), vec![carol]);
    assert!(server.devices.holders(alone).is_empty());
    assert!(block_on(c.core.list_devices(kept)).unwrap().iter().all(|d| d.user_id != ANNA));
    // The others go on, and are told to rotate.
    assert!(server.devices.take_wakeups(block_on(c.core.device_id())).iter().any(|w| matches!(w, crate::harness::DeviceWakeup::Rotate { group_id } if *group_id == kept)));
    block_on(c.core.rotate_keys(kept)).unwrap();
    let post = c.create(kept, None, ObjectBody::Post(Post { text: "we go on".into() }));
    c.sync();
    b.sync();
    assert!(block_on(b.core.read_object(kept, post)).is_some());
}
