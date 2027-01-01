//! Integration tests on the testkit: a database per test with every
//! migration applied, skipped without TEST_DATABASE_URL. The handlers are
//! called as the messenger would call them; the router is a stub that
//! answers `CheckMembershipRequest` from the roles a test set and
//! `CheckDeviceOwnerRequest` from the devices it registered, and records
//! every event `relay` sends.

use std::collections::HashMap;
use std::future::Future;
use std::sync::Mutex;

use basable_core::{AppError, Code, Ctx};
use basable_messenger::Route;
use basable_testkit::TestDb;
use chrono::{Duration, Utc};
use interfaces::{RelayHandler, RelaySender, source};
use messages::*;
use relay::handlers::{MAX_VALUE_BYTES, RESTORE_GRACE, WINDOW};
use relay::{Relay, Schema};
use sqlx::AssertSqlSafe;
use uuid::Uuid;

#[tokio::test]
async fn migrations_apply_and_schema_exists() {
    let Some(db) = TestDb::from_env().await else { return };
    let exists: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'nano_relay')")
        .fetch_one(db.migrator())
        .await
        .unwrap();
    assert!(exists, "schema nano_relay must exist after the migrations");
    db.finish().await;
}

// --- the stub router ---

#[derive(Default)]
struct TestRouter {
    roles: Mutex<HashMap<(Uuid, Uuid), Role>>,
    /// What `device` holds: who registered which device id.
    devices: Mutex<HashMap<Uuid, Uuid>>,
    /// How often `relay` asked `device` whose a device is.
    owner_checks: Mutex<usize>,
    heads: Mutex<Vec<GroupHeadAdvanced>>,
    deleted: Mutex<Vec<ObjectDeleted>>,
    requested: Mutex<Vec<HistoryRequested>>,
    ready: Mutex<Vec<HistoryReady>>,
}

impl TestRouter {
    fn member(&self, user_id: Uuid, group_id: Uuid, role: Role) {
        self.roles.lock().unwrap().insert((user_id, group_id), role);
    }

    fn register(&self, user_id: Uuid, device_id: Uuid) {
        self.devices.lock().unwrap().insert(device_id, user_id);
    }

    fn unregister(&self, device_id: Uuid) {
        self.devices.lock().unwrap().remove(&device_id);
    }

    fn owner_checks(&self) -> usize {
        *self.owner_checks.lock().unwrap()
    }
}

#[allow(clippy::manual_async_fn)]
impl Route<CheckDeviceOwnerRequest, Result<DeviceOwnerCheck, AppError>, source::Relay, Ctx> for TestRouter {
    fn route<'a>(&'a self, _ctx: &'a Ctx, msg: CheckDeviceOwnerRequest) -> impl Future<Output = Result<DeviceOwnerCheck, AppError>> + Send + 'a {
        async move {
            *self.owner_checks.lock().unwrap() += 1;
            Ok(DeviceOwnerCheck { owned: self.devices.lock().unwrap().get(&msg.device_id) == Some(&msg.user_id) })
        }
    }
}

#[allow(clippy::manual_async_fn)]
impl Route<CheckMembershipRequest, Result<MembershipCheck, AppError>, source::Relay, Ctx> for TestRouter {
    fn route<'a>(&'a self, _ctx: &'a Ctx, msg: CheckMembershipRequest) -> impl Future<Output = Result<MembershipCheck, AppError>> + Send + 'a {
        async move { Ok(MembershipCheck { role: self.roles.lock().unwrap().get(&(msg.user_id, msg.group_id)).copied() }) }
    }
}

macro_rules! record_route {
    ($msg:ident, $field:ident) => {
        #[allow(clippy::manual_async_fn)]
        impl Route<$msg, (), source::Relay, Ctx> for TestRouter {
            fn route<'a>(&'a self, _ctx: &'a Ctx, msg: $msg) -> impl Future<Output = ()> + Send + 'a {
                async move { self.$field.lock().unwrap().push(msg) }
            }
        }
    };
}

record_route!(GroupHeadAdvanced, heads);
record_route!(ObjectDeleted, deleted);
record_route!(HistoryRequested, requested);
record_route!(HistoryReady, ready);

// --- the fixture ---

struct Fx {
    db: TestDb,
    relay: &'static Relay,
    router: &'static TestRouter,
    ctx: Ctx,
}

async fn fx() -> Option<Fx> {
    let db = TestDb::from_env().await?;
    let relay = Relay::with_pool(db.nano_pool::<Schema>().await);
    Some(Fx { db, relay: Box::leak(Box::new(relay)), router: Box::leak(Box::new(TestRouter::default())), ctx: Ctx::background() })
}

fn user() -> Uuid {
    Uuid::new_v4()
}

fn code_of(e: &AppError) -> Code {
    e.code()
}

fn live(id: Uuid, base_seq: i64, byte: u8) -> PushEntry {
    PushEntry { id, value: Some(vec![byte; 4]), base_seq, deleted: false }
}

fn tombstone(id: Uuid, base_seq: i64) -> PushEntry {
    PushEntry { id, value: None, base_seq, deleted: true }
}

impl Fx {
    fn sender(&self) -> RelaySender<'static, TestRouter> {
        RelaySender::new(self.router)
    }

    /// A device `user` registered with `device`: the only kind `relay`
    /// gives a row.
    fn device(&self, user: Uuid) -> Uuid {
        let id = Uuid::new_v4();
        self.router.register(user, id);
        id
    }

    async fn push(&self, caller: Uuid, device_id: Uuid, group_id: Uuid, objects: Vec<PushEntry>) -> Result<PushResult, AppError> {
        self.push_marked(caller, device_id, group_id, objects, false).await
    }

    async fn push_marked(&self, caller: Uuid, device_id: Uuid, group_id: Uuid, objects: Vec<PushEntry>, quiet: bool) -> Result<PushResult, AppError> {
        self.relay
            .handle_push_objects_request(&self.ctx, PushObjectsRequest { caller, device_id, group_id, objects, quiet }, self.sender())
            .await
    }

    /// A push that must be accepted whole; the seqs assigned.
    async fn push_ok(&self, caller: Uuid, device_id: Uuid, group_id: Uuid, objects: Vec<PushEntry>) -> Vec<i64> {
        match self.push(caller, device_id, group_id, objects).await.unwrap() {
            PushResult::Accepted { accepted, conflicts, .. } => {
                assert!(conflicts.is_empty(), "{conflicts:?}");
                accepted.iter().map(|a| a.seq).collect()
            }
            other => panic!("refused: {other:?}"),
        }
    }

    async fn pull(&self, caller: Uuid, device_id: Uuid, group_id: Uuid, since_seq: i64, limit: i32) -> ChangeSet {
        self.relay
            .handle_pull_changes_request(&self.ctx, PullChangesRequest { caller, device_id, group_id, since_seq, limit }, self.sender())
            .await
            .unwrap()
    }

    async fn ack(&self, caller: Uuid, device_id: Uuid, group_id: Uuid, seq: i64) -> Result<AckResult, AppError> {
        self.relay
            .handle_ack_seq_request(&self.ctx, AckSeqRequest { caller, device_id, group_id, seq }, self.sender())
            .await
    }

    async fn heads(&self, caller: Uuid, device_id: Uuid, group_ids: Vec<Uuid>) -> Vec<Head> {
        self.relay
            .handle_get_heads_request(&self.ctx, GetHeadsRequest { caller, device_id, group_ids }, self.sender())
            .await
            .unwrap()
            .heads
    }

    async fn request_history(&self, caller: Uuid, device_id: Uuid, group_id: Uuid, from_seq: i64, to_seq: i64) -> Result<HistoryRequest, AppError> {
        self.relay
            .handle_request_history_request(
                &self.ctx,
                RequestHistoryRequest { caller, device_id, group_id, from_seq, to_seq, object_id: None },
                self.sender(),
            )
            .await
    }

    async fn get(&self, caller: Uuid, device_id: Uuid, request_id: Uuid) -> Result<HistoryRequest, AppError> {
        self.relay
            .handle_get_history_request_request(&self.ctx, GetHistoryRequestRequest { caller, device_id, request_id }, self.sender())
            .await
    }

    async fn claimable(&self, caller: Uuid, device_id: Uuid, group_id: Uuid) -> Vec<Uuid> {
        self.relay
            .handle_list_history_requests_request(&self.ctx, ListHistoryRequestsRequest { caller, device_id, group_id }, self.sender())
            .await
            .unwrap()
            .requests
            .iter()
            .map(|r| r.id)
            .collect()
    }

    async fn claim(&self, caller: Uuid, device_id: Uuid, request_id: Uuid) -> Result<HistoryRequest, AppError> {
        self.relay
            .handle_claim_history_request(&self.ctx, ClaimHistoryRequest { caller, device_id, request_id }, self.sender())
            .await
    }

    async fn push_history(&self, caller: Uuid, device_id: Uuid, request_id: Uuid, entries: Vec<Entry>, complete: bool) -> Result<PushHistoryResult, AppError> {
        self.relay
            .handle_push_history_request(&self.ctx, PushHistoryRequest { caller, device_id, request_id, entries, complete }, self.sender())
            .await
    }

    async fn left(&self, group_id: Uuid, device_id: Uuid) {
        self.relay
            .handle_device_left_group(&self.ctx, DeviceLeftGroup { group_id, device_id }, self.sender())
            .await
    }

    async fn purge(&self, group_id: Uuid) -> i64 {
        self.relay
            .handle_purge_group_objects_request(&self.ctx, PurgeGroupObjectsRequest { group_id }, self.sender())
            .await
            .unwrap()
            .remaining
    }

    async fn evict(&self) {
        self.relay.tick_evict_objects(&self.ctx, self.sender()).await.unwrap();
    }

    async fn rows(&self, group_id: Uuid) -> Vec<(Uuid, i64, bool)> {
        sqlx::query_as::<_, (Uuid, i64, bool)>("SELECT id, seq, deleted FROM nano_relay.object WHERE group_id = $1 ORDER BY seq")
            .bind(group_id)
            .fetch_all(self.db.superuser())
            .await
            .unwrap()
    }

    async fn age_rows(&self, group_id: Uuid, through_seq: i64) {
        sqlx::query("UPDATE nano_relay.object SET uploaded_at = $2 WHERE group_id = $1 AND seq <= $3")
            .bind(group_id)
            .bind(Utc::now() - WINDOW - Duration::hours(1))
            .bind(through_seq)
            .execute(self.db.superuser())
            .await
            .unwrap();
    }

    async fn age_device(&self, group_id: Uuid, device_id: Uuid) {
        sqlx::query("UPDATE nano_relay.group_device SET updated_at = $3 WHERE group_id = $1 AND device_id = $2")
            .bind(group_id)
            .bind(device_id)
            .bind(Utc::now() - WINDOW - Duration::hours(1))
            .execute(self.db.superuser())
            .await
            .unwrap();
    }

    async fn age_restore(&self, group_id: Uuid) {
        sqlx::query("UPDATE nano_relay.group_head SET restored_at = $2 WHERE group_id = $1")
            .bind(group_id)
            .bind(Utc::now() - RESTORE_GRACE - Duration::minutes(1))
            .execute(self.db.superuser())
            .await
            .unwrap();
    }

    async fn age_claim(&self, request_id: Uuid) {
        sqlx::query("UPDATE nano_relay.history_request SET claimed_at = $2 WHERE id = $1")
            .bind(request_id)
            .bind(Utc::now() - Duration::minutes(6))
            .execute(self.db.superuser())
            .await
            .unwrap();
    }

    /// Moves a request's `created_at` or `completed_at` a window and an
    /// hour back.
    async fn age_request(&self, column: &str, request_id: Uuid) {
        sqlx::query(AssertSqlSafe(format!("UPDATE nano_relay.history_request SET {column} = $2 WHERE id = $1")))
            .bind(request_id)
            .bind(Utc::now() - WINDOW - Duration::hours(1))
            .execute(self.db.superuser())
            .await
            .unwrap();
    }

    async fn device_rows(&self, group_id: Uuid) -> Vec<(Uuid, i64)> {
        sqlx::query_as::<_, (Uuid, i64)>("SELECT device_id, acked_seq FROM nano_relay.group_device WHERE group_id = $1 ORDER BY acked_seq, device_id")
            .bind(group_id)
            .fetch_all(self.db.superuser())
            .await
            .unwrap()
    }

    async fn finish(self) {
        self.db.finish().await;
    }
}

// --- push, pull, ack ---

#[tokio::test]
async fn push_is_a_compare_and_set_on_seq_by_a_holder() {
    let Some(fx) = fx().await else { return };
    let (a, v, g) = (user(), user(), Uuid::new_v4());
    fx.router.member(a, g, Role::Admin);
    fx.router.member(v, g, Role::Viewer);
    let (a1, a2, v1) = (fx.device(a), fx.device(a), fx.device(v));
    let (x, y) = (Uuid::new_v4(), Uuid::new_v4());

    // No row yet: not a holder, whatever the batch holds.
    assert_eq!(fx.push(a, a1, g, vec![live(x, 0, 1)]).await.unwrap(), PushResult::BehindFloor { evicted_through_seq: 0 });
    fx.ack(a, a1, g, 0).await.unwrap();
    assert_eq!(code_of(&fx.push(v, v1, g, vec![live(x, 0, 1)]).await.unwrap_err()), Code::PermissionDenied, "a viewer does not write");
    assert_eq!(code_of(&fx.push(a, a1, g, vec![]).await.unwrap_err()), Code::InvalidArgument);
    let big = PushEntry { id: x, value: Some(vec![0; MAX_VALUE_BYTES + 1]), base_seq: 0, deleted: false };
    assert_eq!(code_of(&fx.push(a, a1, g, vec![big]).await.unwrap_err()), Code::InvalidArgument, "over 1 MiB refuses the batch");

    // A parent and its child in one batch take consecutive seqs.
    assert_eq!(fx.push_ok(a, a1, g, vec![live(x, 0, 1), live(y, 0, 2)]).await, vec![1, 2]);
    let heads = fx.router.heads.lock().unwrap().clone();
    assert_eq!(heads.len(), 1);
    assert_eq!((heads[0].group_id, heads[0].head_seq, heads[0].writer_device), (g, 2, a1));

    // An edit from the current seq takes the next; a stale base conflicts
    // with the current row; a create over an existing row conflicts too.
    assert_eq!(fx.push_ok(a, a1, g, vec![live(x, 1, 3)]).await, vec![3]);
    match fx.push(a, a1, g, vec![live(x, 1, 4), live(y, 2, 5)]).await.unwrap() {
        PushResult::Accepted { accepted, conflicts, head_seq } => {
            assert_eq!(accepted.iter().map(|a| (a.id, a.seq)).collect::<Vec<_>>(), vec![(y, 4)]);
            assert_eq!(conflicts.len(), 1);
            assert_eq!((conflicts[0].id, conflicts[0].current.seq, conflicts[0].current.value.as_deref()), (x, 3, Some(&[3u8; 4][..])));
            assert_eq!(head_seq, 4);
        }
        other => panic!("{other:?}"),
    }
    match fx.push(a, a1, g, vec![live(x, 0, 6)]).await.unwrap() {
        PushResult::Accepted { conflicts, .. } => assert_eq!(conflicts[0].current.seq, 3),
        other => panic!("{other:?}"),
    }

    // A delete is a push: the tombstone takes a seq, has no value, and
    // storage hears of it; a stale delete conflicts; an un-delete from the
    // tombstone's seq is the client's call.
    assert_eq!(fx.push_ok(a, a1, g, vec![tombstone(x, 3)]).await, vec![5]);
    assert_eq!(fx.rows(g).await, vec![(y, 4, false), (x, 5, true)]);
    let deleted = fx.router.deleted.lock().unwrap().clone();
    assert_eq!(deleted.iter().map(|d| d.object_id).collect::<Vec<_>>(), vec![x]);
    match fx.push(a, a2, g, vec![tombstone(x, 3)]).await.unwrap() {
        PushResult::BehindFloor { .. } => {}
        other => panic!("a2 never acked: {other:?}"),
    }
    fx.ack(a, a2, g, 0).await.unwrap();
    match fx.push(a, a2, g, vec![tombstone(x, 3)]).await.unwrap() {
        PushResult::Accepted { conflicts, .. } => assert!(conflicts[0].current.deleted, "the tombstone is the current row"),
        other => panic!("{other:?}"),
    }
    assert_eq!(fx.push_ok(a, a2, g, vec![live(x, 5, 7)]).await, vec![6], "un-deleted from the tombstone's seq");
    assert_eq!(fx.router.heads.lock().unwrap().len(), 5, "one GroupHeadAdvanced per batch that landed something");
    fx.finish().await;
}

#[tokio::test]
async fn a_quiet_push_advances_the_head_and_wakes_nobody() {
    let Some(fx) = fx().await else { return };
    let (a, g) = (user(), Uuid::new_v4());
    let (a1, b1) = (fx.device(a), fx.device(a));
    fx.router.member(a, g, Role::Member);
    fx.ack(a, a1, g, 0).await.unwrap();
    fx.ack(a, b1, g, 0).await.unwrap();
    let (x, y) = (Uuid::new_v4(), Uuid::new_v4());

    // A position and the next one: written like any push, announced to
    // nobody.
    match fx.push_marked(a, a1, g, vec![live(x, 0, 1)], true).await.unwrap() {
        PushResult::Accepted { accepted, head_seq, .. } => assert_eq!((accepted.len(), head_seq), (1, 1)),
        other => panic!("{other:?}"),
    }
    match fx.push_marked(a, a1, g, vec![live(x, 1, 2)], true).await.unwrap() {
        PushResult::Accepted { accepted, head_seq, .. } => assert_eq!((accepted[0].seq, head_seq), (2, 2)),
        other => panic!("{other:?}"),
    }
    assert!(fx.router.heads.lock().unwrap().is_empty(), "no GroupHeadAdvanced for a quiet push");

    // The other device finds the rows at its next pull all the same.
    let page = fx.pull(a, b1, g, 0, 0).await;
    assert_eq!((page.head_seq, page.entries.iter().map(|e| (e.id, e.seq)).collect::<Vec<_>>()), (2, vec![(x, 2)]));

    // A quiet tombstone still tells storage, which cannot know the object
    // has no files; a push that is not quiet wakes as before.
    assert!(matches!(fx.push_marked(a, a1, g, vec![tombstone(x, 2)], true).await.unwrap(), PushResult::Accepted { .. }));
    assert_eq!(fx.router.deleted.lock().unwrap().iter().map(|d| d.object_id).collect::<Vec<_>>(), vec![x]);
    assert!(fx.router.heads.lock().unwrap().is_empty());
    assert_eq!(fx.push_ok(a, a1, g, vec![live(y, 0, 3)]).await, vec![4]);
    let heads = fx.router.heads.lock().unwrap().clone();
    assert_eq!(heads.iter().map(|h| (h.head_seq, h.writer_device)).collect::<Vec<_>>(), vec![(4, a1)]);
    fx.finish().await;
}

#[tokio::test]
async fn pull_pages_the_log_and_acks_are_monotone() {
    let Some(fx) = fx().await else { return };
    let (a, g) = (user(), Uuid::new_v4());
    let (a1, b1) = (fx.device(a), fx.device(a));
    fx.router.member(a, g, Role::Member);
    let empty = fx.pull(a, a1, g, 0, 0).await;
    assert_eq!((empty.entries.len(), empty.head_seq, empty.min_acked_seq, empty.more), (0, 0, None, false), "a group nobody wrote to");
    fx.ack(a, a1, g, 0).await.unwrap();
    let ids: Vec<Uuid> = (0..5).map(|_| Uuid::new_v4()).collect();
    fx.push_ok(a, a1, g, ids.iter().map(|id| live(*id, 0, 1)).collect()).await;

    let page = fx.pull(a, a1, g, 0, 2).await;
    assert_eq!(page.entries.iter().map(|e| e.seq).collect::<Vec<_>>(), vec![1, 2]);
    assert!(page.more);
    assert_eq!((page.head_seq, page.evicted_through_seq, page.min_acked_seq), (5, 0, Some(0)));
    let rest = fx.pull(a, a1, g, 2, 0).await;
    assert_eq!(rest.entries.iter().map(|e| e.seq).collect::<Vec<_>>(), vec![3, 4, 5]);
    assert!(!rest.more);
    assert_eq!(rest.entries[0].value.as_deref(), Some(&[1u8; 4][..]));

    assert_eq!(code_of(&fx.ack(a, b1, g, 3).await.unwrap_err()), Code::FailedPrecondition, "a first ack is 0");
    assert_eq!(code_of(&fx.ack(a, a1, g, 6).await.unwrap_err()), Code::FailedPrecondition, "above the head");
    let r = fx.ack(a, a1, g, 5).await.unwrap();
    assert_eq!((r.evicted_through_seq, r.min_acked_seq), (0, Some(5)));
    assert_eq!(code_of(&fx.ack(a, a1, g, 3).await.unwrap_err()), Code::FailedPrecondition, "backwards");
    fx.ack(a, b1, g, 0).await.unwrap();
    assert_eq!(fx.pull(a, b1, g, 0, 0).await.min_acked_seq, Some(0), "the newcomer pins the minimum");
    assert_eq!(fx.ack(a, a1, g, 0).await.unwrap().min_acked_seq, Some(0), "0 starts over");
    assert_eq!(fx.device_rows(g).await.len(), 2);

    let other = Uuid::new_v4();
    let heads = fx.heads(a, a1, vec![g, other]).await;
    assert_eq!(heads.len(), 1, "a group the caller is not in is left out");
    assert_eq!((heads[0].group_id, heads[0].head_seq, heads[0].min_acked_seq), (g, 5, Some(0)));
    fx.finish().await;
}

#[tokio::test]
async fn concurrent_pushes_take_a_gap_free_sequence() {
    let Some(fx) = fx().await else { return };
    let (a, g) = (user(), Uuid::new_v4());
    let (a1, a2) = (fx.device(a), fx.device(a));
    fx.router.member(a, g, Role::Member);
    fx.ack(a, a1, g, 0).await.unwrap();
    fx.ack(a, a2, g, 0).await.unwrap();
    let n = 25;
    let (left, right) = tokio::join!(
        async {
            let mut seqs = Vec::new();
            for i in 0..n {
                seqs.extend(fx.push_ok(a, a1, g, vec![live(Uuid::new_v4(), 0, i as u8)]).await);
            }
            seqs
        },
        async {
            let mut seqs = Vec::new();
            for i in 0..n {
                seqs.extend(fx.push_ok(a, a2, g, vec![live(Uuid::new_v4(), 0, i as u8)]).await);
            }
            seqs
        }
    );
    let mut all: Vec<i64> = left.into_iter().chain(right).collect();
    all.sort_unstable();
    assert_eq!(all, (1..=2 * n as i64).collect::<Vec<_>>());
    assert_eq!(fx.pull(a, a1, g, 0, 0).await.head_seq, 2 * n as i64);
    fx.finish().await;
}

// --- history ---

#[tokio::test]
async fn history_is_served_by_one_claiming_holder_at_the_original_seqs() {
    let Some(fx) = fx().await else { return };
    let (a, b, g) = (user(), user(), Uuid::new_v4());
    fx.router.member(a, g, Role::Admin);
    fx.router.member(b, g, Role::Viewer);
    let (a1, a2, b1) = (fx.device(a), fx.device(a), fx.device(b));
    fx.ack(a, a1, g, 0).await.unwrap();
    let ids: Vec<Uuid> = (0..4).map(|_| Uuid::new_v4()).collect();
    fx.push_ok(a, a1, g, ids.iter().map(|id| live(*id, 0, 9)).collect()).await;
    fx.push_ok(a, a1, g, vec![tombstone(ids[1], 2)]).await; // seq 5
    fx.ack(a, a1, g, 5).await.unwrap();
    fx.ack(a, a2, g, 5).await.unwrap_err(); // a2 never acked 0
    fx.ack(a, a2, g, 0).await.unwrap();
    fx.ack(a, a2, g, 5).await.unwrap();
    // Evict by ack: b1 is not here yet, so the minimum is 5 and everything goes.
    fx.evict().await;
    assert!(fx.rows(g).await.is_empty());
    assert_eq!(fx.pull(a, a1, g, 0, 0).await.evicted_through_seq, 5);

    // b1 joins: ack 0, asks for everything up to the floor.
    fx.ack(b, b1, g, 0).await.unwrap();
    assert_eq!(code_of(&fx.request_history(b, b1, g, 0, 5).await.unwrap_err()), Code::InvalidArgument);
    let req = fx.request_history(b, b1, g, 1, 5).await.unwrap();
    assert_eq!(req.status, HistoryStatus::Open);
    assert_eq!(req.through_seq, 0, "nothing pushed yet: from_seq - 1");
    let seen = fx.get(b, b1, req.id).await.unwrap();
    assert_eq!((seen.status, seen.through_seq), (HistoryStatus::Open, 0), "the requester reads its own request");
    let asked = fx.router.requested.lock().unwrap().clone();
    assert_eq!(asked.len(), 1);
    let mut devices = asked[0].devices.clone();
    devices.sort();
    let mut holders = vec![a1, a2];
    holders.sort();
    assert_eq!(devices, holders, "the holders, the requester excluded");
    assert_eq!(fx.claimable(a, a1, g).await, vec![req.id]);

    // Claims: not the requester, only a holder, first wins.
    assert_eq!(code_of(&fx.claim(b, b1, req.id).await.unwrap_err()), Code::InvalidArgument);
    let (c1, c2) = tokio::join!(fx.claim(a, a1, req.id), fx.claim(a, a2, req.id));
    let (c1, c2) = (c1.unwrap(), c2.unwrap());
    let winners = [c1.status, c2.status].iter().filter(|s| **s == HistoryStatus::Claimed).count();
    assert_eq!(winners, 1, "{c1:?} {c2:?}");
    let claimer = if c1.status == HistoryStatus::Claimed { a1 } else { a2 };
    let other = if claimer == a1 { a2 } else { a1 };
    assert_eq!(fx.claim(a, claimer, req.id).await.unwrap().status, HistoryStatus::Claimed, "the claimer again");
    assert!(fx.claimable(a, a1, g).await.is_empty(), "claimed: not listed");
    let seen = fx.get(b, b1, req.id).await.unwrap();
    assert_eq!((seen.status, seen.claimed_by), (HistoryStatus::Taken, None), "claimed by another, as the requester sees it: the claimer unnamed");
    assert_eq!(fx.claim(a, other, req.id).await.unwrap().claimed_by, None, "nor named to a holder that lost the claim");
    let mine = fx.get(a, claimer, req.id).await.unwrap();
    assert_eq!((mine.status, mine.claimed_by), (HistoryStatus::Claimed, Some(claimer)), "and as the claimer sees it");

    // Only the claimer pushes, oldest first, inside the range; rows land at
    // their original seqs, the tombstone as a tombstone, the head stays.
    let entry = |i: usize, seq: i64| Entry { id: ids[i], value: Some(vec![9; 4]), seq, deleted: false };
    assert_eq!(code_of(&fx.push_history(a, other, req.id, vec![entry(0, 1)], false).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(code_of(&fx.push_history(a, claimer, req.id, vec![entry(2, 3), entry(0, 1)], false).await.unwrap_err()), Code::InvalidArgument);
    assert_eq!(code_of(&fx.push_history(a, claimer, req.id, vec![entry(0, 6)], false).await.unwrap_err()), Code::InvalidArgument);
    let first = fx.push_history(a, claimer, req.id, vec![entry(0, 1), entry(2, 3)], false).await.unwrap();
    assert_eq!((first.inserted, first.skipped, first.through_seq, first.complete), (2, 0, 3, false));
    let ready = fx.router.ready.lock().unwrap().clone();
    assert_eq!((ready[0].requester_device, ready[0].through_seq, ready[0].complete), (b1, 3, false));
    let seen = fx.get(b, b1, req.id).await.unwrap();
    assert_eq!((seen.status, seen.through_seq), (HistoryStatus::Taken, 3), "the page's progress, readable without the wake-up");

    // Meanwhile a1 edits object 0 at a new seq: the re-push of its old row is
    // skipped, the current row wins.
    fx.push_ok(a, a1, g, vec![live(ids[0], 1, 1)]).await; // seq 6
    let last = fx
        .push_history(a, claimer, req.id, vec![entry(0, 1), entry(3, 4), Entry { id: ids[1], value: None, seq: 5, deleted: true }], true)
        .await
        .unwrap();
    assert_eq!((last.inserted, last.skipped, last.through_seq, last.complete), (2, 1, 5, true));
    assert_eq!(fx.rows(g).await, vec![(ids[2], 3, false), (ids[3], 4, false), (ids[1], 5, true), (ids[0], 6, false)]);
    let set = fx.pull(b, b1, g, 0, 0).await;
    assert_eq!((set.head_seq, set.evicted_through_seq), (6, 5), "neither head nor floor moved");
    assert_eq!(code_of(&fx.push_history(a, claimer, req.id, vec![], true).await.unwrap_err()), Code::NotFound, "complete: gone for the claimer");
    let done = fx.get(b, b1, req.id).await.unwrap();
    assert_eq!((done.status, done.through_seq), (HistoryStatus::Complete, 5), "complete is the whole range, and the requester reads it");
    assert_eq!(code_of(&fx.claim(a, other, req.id).await.unwrap_err()), Code::NotFound, "complete: not claimable");
    assert!(fx.claimable(a, other, g).await.is_empty(), "complete: not listed");

    // b1 pages and acks the restored rows past the floor: a holder now.
    fx.ack(b, b1, g, 6).await.unwrap();
    assert_eq!(fx.push(b, b1, g, vec![live(Uuid::new_v4(), 0, 1)]).await.unwrap_err().code(), Code::PermissionDenied, "a holder, but a viewer");

    // A request from a group with no other holder is unfillable at once.
    let lonely = Uuid::new_v4();
    fx.router.member(a, lonely, Role::Admin);
    fx.ack(a, a1, lonely, 0).await.unwrap();
    let none = fx.request_history(a, a1, lonely, 1, 1).await.unwrap();
    assert_eq!(none.status, HistoryStatus::Unfillable);
    assert!(none.id.is_nil());
    assert_eq!(fx.router.requested.lock().unwrap().len(), 1, "nothing asked, nothing stored");

    // The restore left the witness, so the same range would be complete on
    // the spot; past the grace, eviction clears it and a request is open
    // again. An abandoned claim is taken over after five minutes.
    fx.age_restore(g).await;
    fx.evict().await;
    let again = fx.request_history(b, b1, g, 1, 5).await.unwrap();
    assert_eq!(again.status, HistoryStatus::Open, "the witness went with the rows");
    assert_eq!(fx.claim(a, a1, again.id).await.unwrap().status, HistoryStatus::Claimed);
    assert_eq!(fx.claim(a, a2, again.id).await.unwrap().status, HistoryStatus::Taken);
    assert!(fx.claimable(a, a2, g).await.is_empty());
    fx.age_claim(again.id).await;
    assert_eq!(fx.claimable(a, a2, g).await, vec![again.id], "abandoned: listed again");
    assert_eq!(fx.claim(a, a2, again.id).await.unwrap().status, HistoryStatus::Claimed);
    assert_eq!(code_of(&fx.push_history(a, a1, again.id, vec![], true).await.unwrap_err()), Code::PermissionDenied, "the first claimer lost it");
    fx.finish().await;
}

#[tokio::test]
async fn a_restore_leaves_a_witness_for_the_next_joiner_and_a_grace_on_eviction() {
    let Some(fx) = fx().await else { return };
    let (a, b, c, d, g) = (user(), user(), user(), user(), Uuid::new_v4());
    for u in [a, b, c, d] {
        fx.router.member(u, g, Role::Member);
    }
    let (a1, b1, c1, d1) = (fx.device(a), fx.device(b), fx.device(c), fx.device(d));
    fx.ack(a, a1, g, 0).await.unwrap();
    let ids: Vec<Uuid> = (0..3).map(|_| Uuid::new_v4()).collect();
    fx.push_ok(a, a1, g, ids.iter().map(|id| live(*id, 0, 7)).collect()).await; // seqs 1..=3
    fx.ack(a, a1, g, 3).await.unwrap();
    fx.evict().await;
    assert!(fx.rows(g).await.is_empty());
    let entries: Vec<Entry> = ids.iter().enumerate().map(|(i, id)| Entry { id: *id, value: Some(vec![7; 4]), seq: i as i64 + 1, deleted: false }).collect();

    // b1 joins and is served; the restore leaves the witness.
    fx.ack(b, b1, g, 0).await.unwrap();
    let req = fx.request_history(b, b1, g, 1, 3).await.unwrap();
    assert_eq!(fx.claim(a, a1, req.id).await.unwrap().status, HistoryStatus::Claimed);
    fx.push_history(a, a1, req.id, entries, true).await.unwrap();
    fx.ack(b, b1, g, 3).await.unwrap();
    let announced = fx.router.requested.lock().unwrap().len();

    // c1 joins within the grace: the range is in the window, so its request
    // is complete on the spot, nothing stored, nobody woken.
    fx.ack(c, c1, g, 0).await.unwrap();
    let at_once = fx.request_history(c, c1, g, 1, 3).await.unwrap();
    assert_eq!((at_once.status, at_once.through_seq), (HistoryStatus::Complete, 3));
    assert!(at_once.id.is_nil(), "nothing stored");
    assert_eq!(fx.router.requested.lock().unwrap().len(), announced, "nobody woken");
    assert_eq!(fx.pull(c, c1, g, 0, 0).await.entries.len(), 3, "the rows are there to page");
    fx.ack(c, c1, g, 3).await.unwrap();

    // Every device has acked the restored rows, but the grace keeps them;
    // past it the ack rule applies and the witness goes with the rows.
    fx.evict().await;
    assert_eq!(fx.rows(g).await.len(), 3, "within the grace");
    fx.age_restore(g).await;
    fx.evict().await;
    assert!(fx.rows(g).await.is_empty(), "past the grace");
    fx.ack(d, d1, g, 0).await.unwrap();
    let later = fx.request_history(d, d1, g, 1, 3).await.unwrap();
    assert_eq!(later.status, HistoryStatus::Open, "the next joiner needs a holder again");
    assert_eq!(fx.router.requested.lock().unwrap().len(), announced + 1);
    fx.finish().await;
}

#[tokio::test]
async fn two_joiners_at_once_are_served_by_one_upload() {
    let Some(fx) = fx().await else { return };
    let (a, b, c, g) = (user(), user(), user(), Uuid::new_v4());
    for u in [a, b, c] {
        fx.router.member(u, g, Role::Member);
    }
    let (a1, b1, c1) = (fx.device(a), fx.device(b), fx.device(c));
    fx.ack(a, a1, g, 0).await.unwrap();
    let ids: Vec<Uuid> = (0..3).map(|_| Uuid::new_v4()).collect();
    fx.push_ok(a, a1, g, ids.iter().map(|id| live(*id, 0, 7)).collect()).await;
    fx.ack(a, a1, g, 3).await.unwrap();
    fx.evict().await;

    // Two requests for the same range: the second is stored but neither
    // announced nor listed; it completes with the first.
    fx.ack(b, b1, g, 0).await.unwrap();
    fx.ack(c, c1, g, 0).await.unwrap();
    let first = fx.request_history(b, b1, g, 1, 3).await.unwrap();
    let announced = fx.router.requested.lock().unwrap().len();
    let second = fx.request_history(c, c1, g, 1, 3).await.unwrap();
    assert_eq!(second.status, HistoryStatus::Open);
    assert_eq!(fx.router.requested.lock().unwrap().len(), announced, "a covered request is not announced");
    assert_eq!(fx.claimable(a, a1, g).await, vec![first.id], "nor listed");

    assert_eq!(fx.claim(a, a1, first.id).await.unwrap().status, HistoryStatus::Claimed);
    let entries: Vec<Entry> = ids.iter().enumerate().map(|(i, id)| Entry { id: *id, value: Some(vec![7; 4]), seq: i as i64 + 1, deleted: false }).collect();
    fx.push_history(a, a1, first.id, entries, true).await.unwrap();
    let mut woken: Vec<Uuid> = fx.router.ready.lock().unwrap().iter().filter(|r| r.complete).map(|r| r.requester_device).collect();
    woken.sort();
    let mut both = vec![b1, c1];
    both.sort();
    assert_eq!(woken, both, "both requesters hear complete");
    let done = fx.get(c, c1, second.id).await.unwrap();
    assert_eq!((done.status, done.through_seq), (HistoryStatus::Complete, 3), "the covered request completed with the covering one");
    assert!(fx.claimable(a, a1, g).await.is_empty());
    fx.finish().await;
}

// --- eviction ---

#[tokio::test]
async fn eviction_by_ack_and_by_age_moves_the_floor_and_drops_stale_devices() {
    let Some(fx) = fx().await else { return };
    let (a, g) = (user(), Uuid::new_v4());
    fx.router.member(a, g, Role::Member);
    let (a1, a2, a3) = (fx.device(a), fx.device(a), fx.device(a));
    for d in [a1, a2, a3] {
        fx.ack(a, d, g, 0).await.unwrap();
    }
    let ids: Vec<Uuid> = (0..6).map(|_| Uuid::new_v4()).collect();
    fx.push_ok(a, a1, g, ids.iter().map(|id| live(*id, 0, 1)).collect()).await; // seqs 1..=6

    // By ack: the minimum is a3's 0, nothing goes; then a3 catches up to 2.
    fx.ack(a, a1, g, 6).await.unwrap();
    fx.ack(a, a2, g, 4).await.unwrap();
    fx.evict().await;
    assert_eq!(fx.rows(g).await.len(), 6, "a3 at 0 pins everything");
    fx.ack(a, a3, g, 2).await.unwrap();
    fx.evict().await;
    assert_eq!(fx.rows(g).await.iter().map(|r| r.1).collect::<Vec<_>>(), vec![3, 4, 5, 6]);
    assert_eq!(fx.pull(a, a1, g, 0, 0).await.evicted_through_seq, 2);

    // By age: seqs 3 and 4 are old; a3 (acked 2, below the new floor 4)
    // has not acked within the window and is evicted; a2 (acked 4, at the
    // floor) stays; a device below the floor that acked recently stays.
    let a4 = fx.device(a);
    fx.ack(a, a4, g, 0).await.unwrap();
    fx.age_rows(g, 4).await;
    fx.age_device(g, a3).await;
    fx.evict().await;
    assert_eq!(fx.rows(g).await.iter().map(|r| r.1).collect::<Vec<_>>(), vec![5, 6]);
    assert_eq!(fx.pull(a, a1, g, 0, 0).await.evicted_through_seq, 4);
    let mut devices: Vec<Uuid> = fx.device_rows(g).await.iter().map(|d| d.0).collect();
    devices.sort();
    let mut expected = vec![a1, a2, a4];
    expected.sort();
    assert_eq!(devices, expected, "a3 evicted with the rows it never acked; a4 is catching up");

    // a3 comes back: below the floor, so it starts over; a push before that
    // is refused.
    assert_eq!(fx.push(a, a3, g, vec![live(Uuid::new_v4(), 0, 1)]).await.unwrap(), PushResult::BehindFloor { evicted_through_seq: 4 });
    fx.ack(a, a3, g, 0).await.unwrap();
    assert_eq!(fx.push(a, a3, g, vec![live(Uuid::new_v4(), 0, 1)]).await.unwrap(), PushResult::BehindFloor { evicted_through_seq: 4 }, "ack 0 is below the floor too");
    fx.ack(a, a3, g, 6).await.unwrap();
    fx.push_ok(a, a3, g, vec![live(Uuid::new_v4(), 0, 1)]).await;

    // A device that left loses its row; the purge empties the group.
    fx.left(g, a4).await;
    assert_eq!(fx.device_rows(g).await.len(), 3);
    assert_eq!(fx.purge(g).await, 0);
    assert_eq!(fx.purge(g).await, 0, "idempotent");
    assert!(fx.rows(g).await.is_empty() && fx.device_rows(g).await.is_empty());
    assert_eq!(fx.pull(a, a1, g, 0, 0).await.head_seq, 0, "the counter is gone too");
    fx.finish().await;
}

#[tokio::test]
async fn old_history_requests_expire() {
    let Some(fx) = fx().await else { return };
    let (a, b, g) = (user(), user(), Uuid::new_v4());
    fx.router.member(a, g, Role::Admin);
    fx.router.member(b, g, Role::Member);
    let (a1, b1) = (fx.device(a), fx.device(b));
    fx.ack(a, a1, g, 0).await.unwrap();
    fx.push_ok(a, a1, g, vec![live(Uuid::new_v4(), 0, 1)]).await;
    fx.ack(a, a1, g, 1).await.unwrap();
    fx.ack(b, b1, g, 0).await.unwrap();
    let req = fx.request_history(b, b1, g, 1, 1).await.unwrap();
    fx.age_request("created_at", req.id).await;
    fx.relay.tick_expire_history_requests(&fx.ctx, fx.sender()).await.unwrap();
    assert!(fx.claimable(a, a1, g).await.is_empty());
    assert_eq!(code_of(&fx.claim(a, a1, req.id).await.unwrap_err()), Code::NotFound);
    assert_eq!(code_of(&fx.get(b, b1, req.id).await.unwrap_err()), Code::NotFound, "swept: the requester asks again");

    // A request completed late keeps a window from its completion, so the
    // requester still reads `complete`.
    let late = fx.request_history(b, b1, g, 1, 1).await.unwrap();
    assert_eq!(fx.claim(a, a1, late.id).await.unwrap().status, HistoryStatus::Claimed);
    fx.push_history(a, a1, late.id, vec![], true).await.unwrap();
    fx.age_request("created_at", late.id).await;
    fx.relay.tick_expire_history_requests(&fx.ctx, fx.sender()).await.unwrap();
    assert_eq!(fx.get(b, b1, late.id).await.unwrap().status, HistoryStatus::Complete, "made a window ago, completed just now: kept");
    fx.age_request("completed_at", late.id).await;
    fx.relay.tick_expire_history_requests(&fx.ctx, fx.sender()).await.unwrap();
    assert_eq!(code_of(&fx.get(b, b1, late.id).await.unwrap_err()), Code::NotFound, "completed a window ago: swept");
    fx.finish().await;
}

// --- a device id is its user's ---

impl Fx {
    async fn owner_of(&self, group_id: Uuid, device_id: Uuid) -> Option<Uuid> {
        sqlx::query_scalar::<_, Option<Uuid>>("SELECT user_id FROM nano_relay.group_device WHERE group_id = $1 AND device_id = $2")
            .bind(group_id)
            .bind(device_id)
            .fetch_one(self.db.superuser())
            .await
            .unwrap()
    }
}

#[tokio::test]
async fn a_device_id_acts_only_for_the_user_who_registered_it() {
    let Some(fx) = fx().await else { return };
    let (a, m, b, g) = (user(), user(), user(), Uuid::new_v4());
    fx.router.member(a, g, Role::Admin);
    fx.router.member(m, g, Role::Member);
    fx.router.member(b, g, Role::Member);
    let (a1, m1, b1) = (fx.device(a), fx.device(m), fx.device(b));
    fx.ack(a, a1, g, 0).await.unwrap();
    fx.ack(m, m1, g, 0).await.unwrap();
    assert_eq!(fx.owner_of(g, a1).await, Some(a), "the row carries the user device answered for");
    let ids: Vec<Uuid> = (0..3).map(|_| Uuid::new_v4()).collect();
    fx.push_ok(a, a1, g, ids.iter().map(|id| live(*id, 0, 1)).collect()).await; // seqs 1..=3
    fx.ack(a, a1, g, 3).await.unwrap();
    fx.ack(m, m1, g, 3).await.unwrap();
    fx.evict().await;
    assert_eq!(fx.pull(a, a1, g, 0, 0).await.evicted_through_seq, 3);

    // Another member names a1: it neither resets its ack (which would make
    // a1 throw the group away at its next push) nor moves it, nor writes,
    // nor asks for history as it.
    assert_eq!(code_of(&fx.ack(m, a1, g, 0).await.unwrap_err()), Code::PermissionDenied, "a reset of another member's cursor");
    assert_eq!(code_of(&fx.ack(m, a1, g, 3).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(code_of(&fx.push(m, a1, g, vec![live(Uuid::new_v4(), 0, 1)]).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(code_of(&fx.request_history(m, a1, g, 1, 3).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(fx.device_rows(g).await.iter().find(|d| d.0 == a1).map(|d| d.1), Some(3), "a1's ack is where a1 left it");
    fx.push_ok(a, a1, g, vec![live(Uuid::new_v4(), 0, 1)]).await; // seq 4: a1 is still a holder

    // A device id nobody registered gets no row, so it pins no minimum; a
    // device another user registered gets none under this caller either.
    let invented = Uuid::new_v4();
    assert_eq!(code_of(&fx.ack(m, invented, g, 0).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(code_of(&fx.ack(m, b1, g, 0).await.unwrap_err()), Code::PermissionDenied, "before its owner ever acked");
    assert_eq!(code_of(&fx.push(m, invented, g, vec![live(Uuid::new_v4(), 0, 1)]).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(code_of(&fx.request_history(m, invented, g, 1, 3).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(fx.device_rows(g).await.len(), 2, "no row was made");

    // The owner's own calls are unchanged, and a claim or a history push
    // under another member's device is refused.
    fx.ack(b, b1, g, 0).await.unwrap();
    let req = fx.request_history(b, b1, g, 1, 3).await.unwrap();
    assert_eq!(req.status, HistoryStatus::Open);
    assert_eq!(code_of(&fx.claim(m, a1, req.id).await.unwrap_err()), Code::PermissionDenied, "a claim as another member's device");
    assert_eq!(fx.claim(a, a1, req.id).await.unwrap().status, HistoryStatus::Claimed);
    let entry = Entry { id: ids[0], value: Some(vec![1; 4]), seq: 1, deleted: false };
    assert_eq!(code_of(&fx.push_history(m, a1, req.id, vec![entry.clone()], true).await.unwrap_err()), Code::PermissionDenied, "a push under another member's claim");
    assert!(fx.rows(g).await.iter().all(|r| r.1 > 3), "nothing was re-inserted");
    fx.push_history(a, a1, req.id, vec![entry], true).await.unwrap();

    // Once a row has its owner, device is not asked again: an ack, a push
    // and a history call of a bound device cost no messenger round trip.
    let before = fx.router.owner_checks();
    fx.ack(a, a1, g, 4).await.unwrap();
    fx.push_ok(a, a1, g, vec![live(Uuid::new_v4(), 0, 1)]).await;
    fx.ack(a, a1, g, 5).await.unwrap();
    assert_eq!(fx.claimable(a, a1, g).await.len(), 0);
    assert_eq!(fx.router.owner_checks(), before, "the row answers whose the device is");

    // A device that was removed is nobody's: its old row acts for its old
    // owner only while device still knows it, and 0 (a fresh row, or a
    // start over) always asks.
    fx.router.unregister(m1);
    assert_eq!(code_of(&fx.ack(m, m1, g, 0).await.unwrap_err()), Code::PermissionDenied, "a removed device does not start over");
    fx.left(g, m1).await;
    assert_eq!(code_of(&fx.ack(m, m1, g, 0).await.unwrap_err()), Code::PermissionDenied, "nor come back");
    assert_eq!(code_of(&fx.push(m, m1, g, vec![live(Uuid::new_v4(), 0, 1)]).await.unwrap_err()), Code::PermissionDenied);
    fx.finish().await;
}

/// The migrations directory as the database stood before a version: the
/// files below it, copied where the harness can read them as a directory.
fn migrations_before(version: &str) -> std::path::PathBuf {
    let all = basable_testkit::runfile("db/app/migrations");
    let tmp = std::env::var_os("TEST_TMPDIR").map_or_else(std::env::temp_dir, std::path::PathBuf::from);
    let dir = tmp.join(format!("relay-migrations-{}", Uuid::new_v4().simple()));
    std::fs::create_dir_all(&dir).unwrap();
    for entry in std::fs::read_dir(&all).unwrap() {
        let path = entry.unwrap().path();
        let name = path.file_name().unwrap().to_str().unwrap().to_owned();
        if name.ends_with(".sql") && name.as_str() < version {
            std::fs::copy(&path, dir.join(&name)).unwrap();
        }
    }
    dir
}

#[tokio::test]
async fn the_2027_migrations_apply_over_rows_that_are_there() {
    // The database is live: the two relay migrations of 2027-01-01 run on
    // tables that hold rows. This one builds the schema as it stood, fills
    // it, applies the rest, and then runs the handlers over what was there.
    let old = migrations_before("2027");
    let Some(db) = TestDb::from_env_with_migrations(&old).await else { return };
    let (a, m, g, h) = (user(), user(), Uuid::new_v4(), Uuid::new_v4());
    let (a1, gone) = (Uuid::new_v4(), Uuid::new_v4());
    let (x, y) = (Uuid::new_v4(), Uuid::new_v4());
    for (id, group_id, seq) in [(x, g, 1_i64), (y, g, 2), (Uuid::new_v4(), h, 1)] {
        sqlx::query("INSERT INTO nano_relay.object (id, group_id, value, seq, deleted, uploaded_at) VALUES ($1, $2, $3, $4, false, clock_timestamp())")
            .bind(id)
            .bind(group_id)
            .bind(vec![7u8; 4])
            .bind(seq)
            .execute(db.superuser())
            .await
            .unwrap();
    }
    sqlx::query("INSERT INTO nano_relay.group_head (group_id, head_seq, evicted_through_seq, restored_through_seq) VALUES ($1, 2, 0, 0)")
        .bind(g)
        .execute(db.superuser())
        .await
        .unwrap();
    for device_id in [a1, gone] {
        sqlx::query("INSERT INTO nano_relay.group_device (group_id, device_id, acked_seq, updated_at) VALUES ($1, $2, 2, clock_timestamp())")
            .bind(g)
            .bind(device_id)
            .execute(db.superuser())
            .await
            .unwrap();
    }

    let all = basable_db::migrate::read_dir(&basable_testkit::runfile("db/app/migrations")).unwrap();
    let applied = basable_db::migrate::apply(db.migrator(), &all, &[]).await.unwrap();
    assert_eq!(applied.iter().filter(|v| v.starts_with("2027")).count(), applied.len(), "only the new versions were missing: {applied:?}");
    assert!(applied.len() >= 2, "{applied:?}");

    let relay = Relay::with_pool(db.nano_pool::<Schema>().await);
    let fx = Fx { db, relay: Box::leak(Box::new(relay)), router: Box::leak(Box::new(TestRouter::default())), ctx: Ctx::background() };
    fx.router.member(a, g, Role::Admin);
    fx.router.member(m, g, Role::Member);
    fx.router.register(a, a1);

    // The rows are where they were, and an id is now its group's: the one
    // h holds no longer stands in g's way, nor g's in h's.
    assert_eq!(fx.rows(g).await, vec![(x, 1, false), (y, 2, false)]);
    assert_eq!(fx.rows(h).await.len(), 1);
    assert_eq!(fx.owner_of(g, a1).await, None, "a row from before the column has no owner yet");

    // Such a row acts for nobody until device says whose the device is:
    // another member cannot take it, its owner's next call binds it, and
    // from then on device is not asked.
    assert_eq!(code_of(&fx.ack(m, a1, g, 2).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(code_of(&fx.ack(m, a1, g, 0).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(code_of(&fx.push(m, a1, g, vec![live(Uuid::new_v4(), 0, 1)]).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(fx.owner_of(g, a1).await, None, "a refused call binds nothing");
    assert_eq!(fx.push_ok(a, a1, g, vec![live(x, 1, 9)]).await, vec![3], "the owner's first call after the deploy: bound, and a holder as before");
    assert_eq!(fx.owner_of(g, a1).await, Some(a));
    let before = fx.router.owner_checks();
    fx.ack(a, a1, g, 3).await.unwrap();
    assert_eq!(fx.router.owner_checks(), before);
    assert_eq!(code_of(&fx.ack(m, a1, g, 3).await.unwrap_err()), Code::PermissionDenied);

    // A row whose device is gone from `device` stays nobody's, for its old
    // owner too, until the age rule or DeviceLeftGroup takes it.
    assert_eq!(code_of(&fx.ack(a, gone, g, 2).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(fx.owner_of(g, gone).await, None);
    std::fs::remove_dir_all(&old).ok();
    fx.finish().await;
}

// --- an object is its group and its id ---

#[tokio::test]
async fn an_id_in_one_group_holds_nothing_in_another() {
    let Some(fx) = fx().await else { return };
    // x was removed from g and knows its object ids; it keeps a group of
    // its own, h, where it is the only member and never acks past 0, so
    // nothing there is evicted for the whole window.
    let (a, b, x, g, h) = (user(), user(), user(), Uuid::new_v4(), Uuid::new_v4());
    fx.router.member(a, g, Role::Admin);
    fx.router.member(b, g, Role::Member);
    fx.router.member(x, h, Role::Admin);
    let (a1, b1, x1) = (fx.device(a), fx.device(b), fx.device(x));
    fx.ack(a, a1, g, 0).await.unwrap();
    fx.ack(x, x1, h, 0).await.unwrap();
    let (post, profile, old) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
    assert_eq!(fx.push_ok(a, a1, g, vec![live(post, 0, 1), live(old, 0, 1)]).await, vec![1, 2]);
    fx.ack(a, a1, g, 2).await.unwrap();
    fx.evict().await;
    assert!(fx.rows(g).await.is_empty(), "g's rows are evicted: every device acked them");

    // The squat: the same ids, one byte each, in h.
    let squat = |id| PushEntry { id, value: Some(vec![0]), base_seq: 0, deleted: false };
    assert_eq!(fx.push_ok(x, x1, h, vec![squat(post), squat(profile), squat(old)]).await, vec![1, 2, 3]);

    // g edits and deletes its own objects, and creates the one it had not
    // made yet, as if h did not exist.
    assert_eq!(fx.push_ok(a, a1, g, vec![live(post, 1, 2)]).await, vec![3], "an edit of an evicted row by a holder");
    assert_eq!(fx.push_ok(a, a1, g, vec![live(profile, 0, 3)]).await, vec![4], "a derived id nobody in g had used");
    assert_eq!(fx.push_ok(a, a1, g, vec![tombstone(post, 3)]).await, vec![5]);
    assert_eq!(fx.rows(g).await, vec![(profile, 4, false), (post, 5, true)]);
    assert_eq!(fx.rows(h).await, vec![(post, 1, false), (profile, 2, false), (old, 3, false)], "h's rows are h's, untouched");
    assert_eq!(fx.router.deleted.lock().unwrap().iter().map(|d| (d.group_id, d.object_id)).collect::<Vec<_>>(), vec![(g, post)], "storage hears of g's object");

    // A stale base in g conflicts with g's row, never with h's.
    match fx.push(a, a1, g, vec![live(profile, 0, 4)]).await.unwrap() {
        PushResult::Accepted { conflicts, .. } => assert_eq!((conflicts[0].current.seq, conflicts[0].current.value.as_deref()), (4, Some(&[3u8; 4][..]))),
        other => panic!("{other:?}"),
    }

    // A history restore in g brings back the row h also has an id for.
    fx.ack(a, a1, g, 5).await.unwrap();
    fx.ack(b, b1, g, 0).await.unwrap();
    let req = fx.request_history(b, b1, g, 1, 2).await.unwrap();
    assert_eq!(fx.claim(a, a1, req.id).await.unwrap().status, HistoryStatus::Claimed);
    let back = fx.push_history(a, a1, req.id, vec![Entry { id: old, value: Some(vec![1; 4]), seq: 2, deleted: false }], true).await.unwrap();
    assert_eq!((back.inserted, back.skipped), (1, 0), "h's row under the id is not the current row of g's object");
    let page = fx.pull(b, b1, g, 0, 0).await;
    assert_eq!(page.entries.iter().map(|e| (e.id, e.seq)).collect::<Vec<_>>(), vec![(old, 2), (profile, 4), (post, 5)], "the joiner receives it");
    assert_eq!(page.entries[0].value.as_deref(), Some(&[1u8; 4][..]), "g's bytes, not the squatter's");
    fx.finish().await;
}

// --- serving history is writing ---

#[tokio::test]
async fn a_viewer_neither_claims_nor_pushes_history() {
    let Some(fx) = fx().await else { return };
    let (a, v, m, b, g) = (user(), user(), user(), user(), Uuid::new_v4());
    fx.router.member(a, g, Role::Admin);
    fx.router.member(v, g, Role::Viewer);
    fx.router.member(m, g, Role::Member);
    fx.router.member(b, g, Role::Member);
    let (a1, v1, m1, b1) = (fx.device(a), fx.device(v), fx.device(m), fx.device(b));
    for (u, d) in [(a, a1), (v, v1), (m, m1)] {
        fx.ack(u, d, g, 0).await.unwrap();
    }
    let ids: Vec<Uuid> = (0..3).map(|_| Uuid::new_v4()).collect();
    fx.push_ok(a, a1, g, ids.iter().map(|id| live(*id, 0, 5)).collect()).await; // seqs 1..=3
    for (u, d) in [(a, a1), (v, v1), (m, m1)] {
        fx.ack(u, d, g, 3).await.unwrap();
    }
    fx.evict().await;
    assert!(fx.rows(g).await.is_empty());

    // The viewer's device holds the group and the key, so what it pushed
    // would open on every device: a tombstone for a post, an altered value,
    // an id the group never had. The claim is refused, and so is the push.
    fx.ack(b, b1, g, 0).await.unwrap();
    let req = fx.request_history(b, b1, g, 1, 3).await.unwrap();
    assert!(fx.router.requested.lock().unwrap()[0].devices.contains(&v1), "a holder, and woken like one");
    assert_eq!(fx.claimable(v, v1, g).await, vec![req.id], "it may look");
    assert_eq!(code_of(&fx.claim(v, v1, req.id).await.unwrap_err()), Code::PermissionDenied, "a viewer does not claim");
    let forged = vec![
        Entry { id: ids[0], value: None, seq: 1, deleted: true },
        Entry { id: ids[1], value: Some(vec![6; 4]), seq: 2, deleted: false },
        Entry { id: Uuid::new_v4(), value: Some(vec![6; 4]), seq: 3, deleted: false },
    ];
    assert_eq!(code_of(&fx.push_history(v, v1, req.id, forged.clone(), true).await.unwrap_err()), Code::PermissionDenied);
    assert_eq!(fx.get(b, b1, req.id).await.unwrap().status, HistoryStatus::Open, "still open for a holder that may write");

    // A claimer that was made a viewer after its claim pushes nothing
    // more: the role is asked at every push.
    assert_eq!(fx.claim(m, m1, req.id).await.unwrap().status, HistoryStatus::Claimed);
    fx.router.member(m, g, Role::Viewer);
    assert_eq!(code_of(&fx.push_history(m, m1, req.id, forged, true).await.unwrap_err()), Code::PermissionDenied);
    assert!(fx.rows(g).await.is_empty(), "nothing a viewer pushed is in the log");
    assert!(fx.router.ready.lock().unwrap().is_empty(), "and the requester was told nothing");

    // The abandoned claim is taken over by a holder that writes, and the
    // history that lands is the one that was in the log.
    fx.age_claim(req.id).await;
    assert_eq!(fx.claim(a, a1, req.id).await.unwrap().status, HistoryStatus::Claimed);
    let real: Vec<Entry> = ids.iter().enumerate().map(|(i, id)| Entry { id: *id, value: Some(vec![5; 4]), seq: i as i64 + 1, deleted: false }).collect();
    let done = fx.push_history(a, a1, req.id, real, true).await.unwrap();
    assert_eq!((done.inserted, done.skipped, done.complete), (3, 0, true));
    assert_eq!(fx.rows(g).await, vec![(ids[0], 1, false), (ids[1], 2, false), (ids[2], 3, false)]);

    // A viewer still reads what was restored, and acks it.
    assert_eq!(fx.pull(v, v1, g, 0, 0).await.entries.len(), 3);
    fx.ack(v, v1, g, 3).await.unwrap();
    fx.finish().await;
}
