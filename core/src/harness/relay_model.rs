//! `relay` in memory: the handlers of `nanoservices/relay/src/handlers.rs`
//! and the sweeps of its `worker.rs`, rule for rule, over maps instead of
//! tables, with a clock the test moves. Membership is a table the test
//! fills (the real relay asks `group`); the wake-ups `device` would push
//! are queued per device for the test to deliver.

use std::sync::Mutex;
use std::collections::{BTreeMap, VecDeque};

use uuid::Uuid;

use crate::api::{ApiError, Code};
use crate::relay::{AckResult, ChangeSet, Conflict, Entry, Head, HistoryRequest, HistoryStatus, PushEntry, PushHistoryResult, PushResult, Relay};
use crate::rng::CoreRng;

/// A value is at most this long.
pub const MAX_VALUE_BYTES: usize = 1024 * 1024;
/// A pull's page when the request says 0, and its ceiling.
pub const DEFAULT_PAGE: i32 = 500;
/// The most a pull returns.
pub const MAX_PAGE: i32 = 2000;
/// A claim this old without `complete` is abandoned.
pub const CLAIM_TAKEOVER_MS: i64 = 5 * 60 * 1000;
/// After a complete restore from seq 1, eviction by ack leaves the group
/// alone this long (`RESTORE_GRACE`).
pub const RESTORE_GRACE_MS: i64 = 30 * 60 * 1000;
/// The window: how long a row stays at most, and how long a device may
/// stay away without starting over.
pub const WINDOW_MS: i64 = 672 * 60 * 60 * 1000;

/// A member's role.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    /// Writes and administers.
    Admin,
    /// Writes.
    Member,
    /// Reads only.
    Viewer,
}

/// What `device` would push to a device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Wakeup {
    /// Another device wrote to the group.
    HeadAdvanced {
        /// The group.
        group_id: Uuid,
        /// Its head now.
        head_seq: i64,
    },
    /// A device asked for history this device, a holder, may serve.
    HistoryRequested {
        /// The request.
        request_id: Uuid,
        /// The group.
        group_id: Uuid,
    },
    /// A holder pushed history for this device's request. Like the real
    /// push (`device`'s `push.rs`), it names no group.
    HistoryReady {
        /// The request.
        request_id: Uuid,
        /// The last seq pushed so far.
        through_seq: i64,
        /// Whether the request is complete.
        complete: bool,
    },
}

/// A row of a group's log. An object is `(group, id)`: the same id in two
/// groups is two objects, so nobody takes an id in one group by writing
/// it in another.
#[derive(Debug, Clone)]
struct Object {
    value: Option<Vec<u8>>,
    seq: i64,
    deleted: bool,
    uploaded_at: i64,
}

#[derive(Debug, Clone, Default)]
struct HeadRow {
    head_seq: i64,
    evicted_through_seq: i64,
    /// The restore witness (`group_head.restored_through_seq`).
    restored_through_seq: i64,
    /// When it was last set (`group_head.restored_at`).
    restored_at: Option<i64>,
}

#[derive(Debug, Clone)]
struct DeviceRow {
    acked_seq: i64,
    updated_at: i64,
}

#[derive(Debug, Clone)]
struct RequestRow {
    group_id: Uuid,
    requester_device: Uuid,
    from_seq: i64,
    to_seq: i64,
    object_id: Option<Uuid>,
    claimed_by: Option<Uuid>,
    claimed_at: Option<i64>,
    through_seq: i64,
    completed_at: Option<i64>,
    created_at: i64,
}

#[derive(Default)]
struct Inner {
    now_ms: i64,
    objects: BTreeMap<(Uuid, Uuid), Object>,
    heads: BTreeMap<Uuid, HeadRow>,
    devices: BTreeMap<(Uuid, Uuid), DeviceRow>,
    requests: BTreeMap<Uuid, RequestRow>,
    members: BTreeMap<(Uuid, Uuid), Role>,
    device_user: BTreeMap<Uuid, Uuid>,
    wakeups: BTreeMap<Uuid, VecDeque<Wakeup>>,
    outage: bool,
    calls: u64,
    pulled: u64,
    /// The objects of every quiet push that wrote, in order.
    quiet: Vec<Vec<Uuid>>,
}

/// The model.
pub struct RelayModel {
    inner: Mutex<Inner>,
    rng: Mutex<CoreRng>,
}

fn err(code: Code, message: impl Into<String>) -> ApiError {
    ApiError::new(code, message)
}

impl Inner {
    /// The group's rows, by object.
    fn rows(&self, group_id: Uuid) -> impl Iterator<Item = (Uuid, &Object)> {
        self.objects.range((group_id, Uuid::nil())..=(group_id, Uuid::max())).map(|((_, id), o)| (*id, o))
    }

    fn user_of(&self, device_id: Uuid) -> Result<Uuid, ApiError> {
        self.device_user.get(&device_id).copied().ok_or_else(|| err(Code::PermissionDenied, "unknown device"))
    }

    fn role(&self, device_id: Uuid, group_id: Uuid) -> Result<Option<Role>, ApiError> {
        let user = self.user_of(device_id)?;
        Ok(self.members.get(&(group_id, user)).copied())
    }

    fn require_member(&self, device_id: Uuid, group_id: Uuid) -> Result<Role, ApiError> {
        self.role(device_id, group_id)?.ok_or_else(|| err(Code::PermissionDenied, "not a member of this group"))
    }

    fn head(&self, group_id: Uuid) -> HeadRow {
        self.heads.get(&group_id).cloned().unwrap_or_default()
    }

    fn ack_of(&self, group_id: Uuid, device_id: Uuid) -> Option<i64> {
        self.devices.get(&(group_id, device_id)).map(|d| d.acked_seq)
    }

    fn is_holder(&self, group_id: Uuid, device_id: Uuid) -> bool {
        let floor = self.head(group_id).evicted_through_seq;
        self.ack_of(group_id, device_id).is_some_and(|a| a >= floor)
    }

    fn min_acked(&self, group_id: Uuid) -> Option<i64> {
        self.devices.iter().filter(|((g, _), _)| *g == group_id).map(|(_, d)| d.acked_seq).min()
    }

    fn holders_except(&self, group_id: Uuid, floor: i64, device_id: Uuid) -> Vec<Uuid> {
        self.devices.iter().filter(|((g, d), row)| *g == group_id && *d != device_id && row.acked_seq >= floor).map(|((_, d), _)| *d).collect()
    }

    fn wake(&mut self, device_id: Uuid, wakeup: Wakeup) {
        self.wakeups.entry(device_id).or_default().push_back(wakeup);
    }

    /// The devices of the group's members, as `device` would find them.
    fn group_devices(&self, group_id: Uuid) -> Vec<Uuid> {
        self.device_user.iter().filter(|(_, u)| self.members.contains_key(&(group_id, **u))).map(|(d, _)| *d).collect()
    }

    fn raise_floor(&mut self, group_id: Uuid, seq: i64) -> i64 {
        let head = self.heads.entry(group_id).or_default();
        head.evicted_through_seq = head.evicted_through_seq.max(seq);
        head.evicted_through_seq
    }

    /// `clear_restored`: an eviction reached the restored rows.
    fn clear_restored(&mut self, group_id: Uuid) {
        if let Some(head) = self.heads.get_mut(&group_id) {
            head.restored_through_seq = 0;
            head.restored_at = None;
        }
    }

    /// `covering_request_exists`: an open whole-range request of the group
    /// reaches `to_seq`, so a new one it covers is not announced.
    fn covering_request_exists(&self, group_id: Uuid, to_seq: i64) -> bool {
        self.requests.values().any(|c| c.group_id == group_id && c.completed_at.is_none() && c.from_seq == 1 && c.object_id.is_none() && c.to_seq >= to_seq)
    }

    /// The `NOT EXISTS` of `claimable_requests`: an older open whole-range
    /// request of the group reaches this one's `to_seq`.
    fn covered_by_older(&self, group_id: Uuid, to_seq: i64, created_at: i64, id: Uuid) -> bool {
        self.requests.iter().any(|(cid, c)| {
            c.group_id == group_id && *cid != id && c.completed_at.is_none() && c.from_seq == 1 && c.object_id.is_none() && c.to_seq >= to_seq && (c.created_at, *cid) < (created_at, id)
        })
    }

    /// `history_msg` in the handlers: the claimer is named only to itself.
    fn request_msg(&self, id: Uuid, r: &RequestRow, device_id: Uuid, status: HistoryStatus) -> HistoryRequest {
        HistoryRequest {
            id,
            group_id: r.group_id,
            requester_device: r.requester_device,
            from_seq: r.from_seq,
            to_seq: r.to_seq,
            object_id: r.object_id,
            claimed_by: r.claimed_by.filter(|d| *d == device_id),
            through_seq: r.through_seq,
            status,
        }
    }

    /// `status_of` in the handlers: where a stored request stands for the
    /// calling device.
    fn status_of(&self, r: &RequestRow, device_id: Uuid) -> HistoryStatus {
        if r.completed_at.is_some() {
            return HistoryStatus::Complete;
        }
        match r.claimed_by {
            None => HistoryStatus::Open,
            Some(d) if d == device_id => HistoryStatus::Claimed,
            Some(_) if r.claimed_at.is_some_and(|t| t < self.now_ms - CLAIM_TAKEOVER_MS) => HistoryStatus::Open,
            Some(_) => HistoryStatus::Taken,
        }
    }
}

impl RelayModel {
    /// A model at time 0 with no groups.
    pub fn new(seed: [u8; 32]) -> RelayModel {
        RelayModel { inner: Mutex::new(Inner::default()), rng: Mutex::new(CoreRng::from_seed(seed)) }
    }

    /// Registers a device as a user's.
    pub fn register_device(&self, device_id: Uuid, user_id: Uuid) {
        self.inner.lock().expect("no poison").device_user.insert(device_id, user_id);
    }

    /// Makes a user a member of a group with a role.
    pub fn add_member(&self, group_id: Uuid, user_id: Uuid, role: Role) {
        self.inner.lock().expect("no poison").members.insert((group_id, user_id), role);
    }

    /// Removes a user from a group; its devices' rows go with it, as
    /// `DeviceLeftGroup` does.
    pub fn remove_member(&self, group_id: Uuid, user_id: Uuid) {
        let mut inner = self.inner.lock().expect("no poison");
        inner.members.remove(&(group_id, user_id));
        let devices: Vec<Uuid> = inner.device_user.iter().filter(|(_, u)| **u == user_id).map(|(d, _)| *d).collect();
        for d in devices {
            inner.devices.remove(&(group_id, d));
        }
    }

    /// `DeviceLeftGroup` for every group: a removed device's rows go, and
    /// the relay no longer knows it.
    pub fn remove_device(&self, device_id: Uuid) {
        let mut inner = self.inner.lock().expect("no poison");
        inner.devices.retain(|(_, d), _| *d != device_id);
        inner.device_user.remove(&device_id);
        inner.wakeups.remove(&device_id);
    }

    /// `PurgeGroupObjectsRequest`: every row, the head, every device row
    /// and history request of the group go, and its members with them.
    pub fn purge_group(&self, group_id: Uuid) {
        let mut inner = self.inner.lock().expect("no poison");
        inner.objects.retain(|(g, _), _| *g != group_id);
        inner.heads.remove(&group_id);
        inner.devices.retain(|(g, _), _| *g != group_id);
        inner.requests.retain(|_, r| r.group_id != group_id);
        inner.members.retain(|(g, _), _| *g != group_id);
    }

    /// The clock.
    pub fn now_ms(&self) -> i64 {
        self.inner.lock().expect("no poison").now_ms
    }

    /// Moves the clock forward.
    pub fn advance(&self, ms: i64) {
        self.inner.lock().expect("no poison").now_ms += ms;
    }

    /// Whether calls fail with `Unavailable` (the network is down).
    pub fn set_outage(&self, outage: bool) {
        self.inner.lock().expect("no poison").outage = outage;
    }

    /// How many calls the model has answered or refused.
    pub fn calls(&self) -> u64 {
        self.inner.lock().expect("no poison").calls
    }

    /// How many entries `pull_changes` has handed out, all devices.
    pub fn pulled(&self) -> u64 {
        self.inner.lock().expect("no poison").pulled
    }

    /// The objects of every quiet push that wrote, oldest first: what the
    /// relay announced to no device.
    pub fn quiet_pushes(&self) -> Vec<Vec<Uuid>> {
        self.inner.lock().expect("no poison").quiet.clone()
    }

    /// The wake-ups queued for a device, oldest first, taken.
    pub fn take_wakeups(&self, device_id: Uuid) -> Vec<Wakeup> {
        self.inner.lock().expect("no poison").wakeups.remove(&device_id).map(Vec::from).unwrap_or_default()
    }

    /// The group's rows as the server holds them, seq ascending.
    pub fn log(&self, group_id: Uuid) -> Vec<Entry> {
        let inner = self.inner.lock().expect("no poison");
        let mut rows: Vec<Entry> = inner.rows(group_id).map(|(id, o)| Entry { id, value: o.value.clone(), seq: o.seq, deleted: o.deleted }).collect();
        rows.sort_by_key(|e| e.seq);
        rows
    }

    /// The user a device is registered to, if it is: whose calls may name
    /// it.
    pub fn owner(&self, device_id: Uuid) -> Option<Uuid> {
        self.inner.lock().expect("no poison").device_user.get(&device_id).copied()
    }

    /// Where the group stands.
    pub fn head(&self, group_id: Uuid) -> (i64, i64) {
        let h = self.inner.lock().expect("no poison").head(group_id);
        (h.head_seq, h.evicted_through_seq)
    }

    /// A device's ack in a group, if it has a row.
    pub fn ack(&self, group_id: Uuid, device_id: Uuid) -> Option<i64> {
        self.inner.lock().expect("no poison").ack_of(group_id, device_id)
    }

    /// The open history requests of a group.
    pub fn open_requests(&self, group_id: Uuid) -> usize {
        self.inner.lock().expect("no poison").requests.values().filter(|r| r.group_id == group_id && r.completed_at.is_none()).count()
    }

    /// `evict_objects`: by ack, then by age.
    pub fn evict(&self) {
        let mut inner = self.inner.lock().expect("no poison");
        let now = inner.now_ms;
        let groups: Vec<Uuid> = inner.heads.keys().copied().collect();
        for group_id in groups {
            if inner.head(group_id).restored_at.is_some_and(|t| t > now - RESTORE_GRACE_MS) {
                // A restore just landed: the rows stay for the grace.
                continue;
            }
            if let Some(min) = inner.min_acked(group_id) {
                inner.objects.retain(|(g, _), o| !(*g == group_id && o.seq <= min));
                inner.raise_floor(group_id, min);
                if min >= 1 {
                    inner.clear_restored(group_id);
                }
            }
        }
        let cutoff = now - WINDOW_MS;
        let mut taken: BTreeMap<Uuid, (i64, i64)> = BTreeMap::new(); // (lowest, highest) seq per group
        inner.objects.retain(|(group_id, _), o| {
            if o.uploaded_at < cutoff {
                let t = taken.entry(*group_id).or_insert((o.seq, o.seq));
                t.0 = t.0.min(o.seq);
                t.1 = t.1.max(o.seq);
                false
            } else {
                true
            }
        });
        for (group_id, (lowest, highest)) in taken {
            let floor = inner.raise_floor(group_id, highest);
            inner.devices.retain(|(g, _), d| !(*g == group_id && d.acked_seq < floor && d.updated_at < cutoff));
            if lowest <= inner.head(group_id).restored_through_seq {
                inner.clear_restored(group_id);
            }
        }
    }

    /// `expire_history_requests`: an open request a window after it was
    /// made, a complete one a window after it completed.
    pub fn expire_requests(&self) {
        let mut inner = self.inner.lock().expect("no poison");
        let cutoff = inner.now_ms - WINDOW_MS;
        inner.requests.retain(|_, r| r.completed_at.unwrap_or(r.created_at) >= cutoff);
    }

    fn call(&self) -> Result<std::sync::MutexGuard<'_, Inner>, ApiError> {
        let mut inner = self.inner.lock().expect("no poison");
        inner.calls += 1;
        if inner.outage {
            return Err(err(Code::Unavailable, "the network is down"));
        }
        Ok(inner)
    }
}

impl Relay for RelayModel {
    async fn push_objects(&self, device_id: Uuid, group_id: Uuid, objects: Vec<PushEntry>, quiet: bool) -> Result<PushResult, ApiError> {
        let mut inner = self.call()?;
        if objects.is_empty() {
            return Err(err(Code::InvalidArgument, "objects: empty batch"));
        }
        for o in &objects {
            if o.base_seq < 0 {
                return Err(err(Code::InvalidArgument, format!("object {}: base_seq negative", o.id)));
            }
            match (&o.value, o.deleted) {
                (Some(v), false) if v.is_empty() => return Err(err(Code::InvalidArgument, format!("object {}: empty value", o.id))),
                (Some(v), _) if v.len() > MAX_VALUE_BYTES => return Err(err(Code::InvalidArgument, format!("object {}: value over 1 MiB", o.id))),
                (None, false) => return Err(err(Code::InvalidArgument, format!("object {}: a live object has a value", o.id))),
                _ => {}
            }
        }
        let mut ids: Vec<Uuid> = objects.iter().map(|o| o.id).collect();
        ids.sort_unstable();
        ids.dedup();
        if ids.len() != objects.len() {
            return Err(err(Code::InvalidArgument, "objects: an id at most once per batch"));
        }
        if inner.require_member(device_id, group_id)? == Role::Viewer {
            return Err(err(Code::PermissionDenied, "a viewer does not write to the log"));
        }
        let now = inner.now_ms;
        let head = inner.head(group_id);
        if !inner.is_holder(group_id, device_id) {
            return Ok(PushResult::BehindFloor { evicted_through_seq: head.evicted_through_seq });
        }
        let mut head_seq = head.head_seq;
        let mut accepted = Vec::new();
        let mut conflicts = Vec::new();
        for o in &objects {
            let current = inner.objects.get(&(group_id, o.id)).cloned();
            match current.as_ref().map(|c| c.seq) {
                Some(seq) if seq != o.base_seq => {
                    let c = current.expect("a conflict has a current row");
                    conflicts.push(Conflict { id: o.id, current: Entry { id: o.id, value: c.value, seq: c.seq, deleted: c.deleted } });
                }
                _ => {
                    head_seq += 1;
                    let value = if o.deleted { None } else { o.value.clone() };
                    inner.objects.insert((group_id, o.id), Object { value, seq: head_seq, deleted: o.deleted, uploaded_at: now });
                    accepted.push(crate::relay::Accepted { id: o.id, seq: head_seq });
                }
            }
        }
        if head_seq != head.head_seq {
            inner.heads.entry(group_id).or_default().head_seq = head_seq;
            // A quiet push (a position, `08-map.md`, L6) wakes nobody, as
            // the relay sends no `GroupHeadAdvanced` for it.
            if quiet {
                inner.quiet.push(objects.iter().map(|o| o.id).collect());
            } else {
                for d in inner.group_devices(group_id) {
                    if d != device_id {
                        inner.wake(d, Wakeup::HeadAdvanced { group_id, head_seq });
                    }
                }
            }
        }
        Ok(PushResult::Accepted { accepted, conflicts, head_seq })
    }

    async fn pull_changes(&self, device_id: Uuid, group_id: Uuid, since_seq: i64, limit: i32) -> Result<ChangeSet, ApiError> {
        let mut inner = self.call()?;
        inner.require_member(device_id, group_id)?;
        if since_seq < 0 || limit < 0 {
            return Err(err(Code::InvalidArgument, "since_seq and limit are not negative"));
        }
        let limit = if limit == 0 { DEFAULT_PAGE } else { limit.min(MAX_PAGE) } as usize;
        let Some(head) = inner.heads.get(&group_id).cloned() else {
            return Ok(ChangeSet { entries: Vec::new(), head_seq: 0, evicted_through_seq: 0, min_acked_seq: None, more: false });
        };
        let mut rows: Vec<Entry> = inner.rows(group_id).filter(|(_, o)| o.seq > since_seq).map(|(id, o)| Entry { id, value: o.value.clone(), seq: o.seq, deleted: o.deleted }).collect();
        rows.sort_by_key(|e| e.seq);
        let more = rows.len() > limit;
        rows.truncate(limit);
        inner.pulled += rows.len() as u64;
        Ok(ChangeSet { entries: rows, head_seq: head.head_seq, evicted_through_seq: head.evicted_through_seq, min_acked_seq: inner.min_acked(group_id), more })
    }

    async fn ack_seq(&self, device_id: Uuid, group_id: Uuid, seq: i64) -> Result<AckResult, ApiError> {
        let mut inner = self.call()?;
        inner.require_member(device_id, group_id)?;
        let head = inner.head(group_id);
        if seq < 0 {
            return Err(err(Code::InvalidArgument, "seq: negative"));
        }
        if seq > head.head_seq {
            return Err(err(Code::FailedPrecondition, "ack above the head"));
        }
        match inner.ack_of(group_id, device_id) {
            _ if seq == 0 => {}
            None => return Err(err(Code::FailedPrecondition, "a device's first ack in a group is 0")),
            Some(c) if seq < c => return Err(err(Code::FailedPrecondition, "ack below the device's own cursor")),
            Some(_) => {}
        }
        let now = inner.now_ms;
        inner.heads.entry(group_id).or_default();
        inner.devices.insert((group_id, device_id), DeviceRow { acked_seq: seq, updated_at: now });
        Ok(AckResult { evicted_through_seq: head.evicted_through_seq, min_acked_seq: inner.min_acked(group_id) })
    }

    async fn get_heads(&self, device_id: Uuid, group_ids: Vec<Uuid>) -> Result<Vec<Head>, ApiError> {
        let inner = self.call()?;
        let mut heads = Vec::new();
        for group_id in group_ids {
            if inner.role(device_id, group_id)?.is_none() {
                continue;
            }
            let h = inner.head(group_id);
            heads.push(Head { group_id, head_seq: h.head_seq, evicted_through_seq: h.evicted_through_seq, min_acked_seq: inner.min_acked(group_id) });
        }
        Ok(heads)
    }

    async fn request_history(&self, device_id: Uuid, group_id: Uuid, from_seq: i64, to_seq: i64, object_id: Option<Uuid>) -> Result<HistoryRequest, ApiError> {
        let mut inner = self.call()?;
        inner.require_member(device_id, group_id)?;
        if from_seq < 1 || to_seq < from_seq {
            return Err(err(Code::InvalidArgument, "from_seq is at least 1 and to_seq at least from_seq"));
        }
        let head = inner.head(group_id);
        let floor = head.evicted_through_seq;
        let whole_range = from_seq == 1 && object_id.is_none();
        let row = RequestRow { group_id, requester_device: device_id, from_seq, to_seq, object_id, claimed_by: None, claimed_at: None, through_seq: from_seq - 1, completed_at: None, created_at: inner.now_ms };
        if whole_range && to_seq <= head.restored_through_seq {
            // The window holds the range already: nothing stored, nobody woken.
            return Ok(inner.request_msg(Uuid::nil(), &RequestRow { through_seq: to_seq, ..row }, device_id, HistoryStatus::Complete));
        }
        let holders = inner.holders_except(group_id, floor, device_id);
        if holders.is_empty() {
            return Ok(inner.request_msg(Uuid::nil(), &row, device_id, HistoryStatus::Unfillable));
        }
        let id = crate::ids::random(&mut self.rng.lock().expect("no poison"));
        let covered = whole_range && inner.covering_request_exists(group_id, to_seq);
        let msg = inner.request_msg(id, &row, device_id, HistoryStatus::Open);
        inner.requests.insert(id, row);
        if !covered {
            for d in holders {
                inner.wake(d, Wakeup::HistoryRequested { request_id: id, group_id });
            }
        }
        Ok(msg)
    }

    async fn get_history_request(&self, device_id: Uuid, request_id: Uuid) -> Result<HistoryRequest, ApiError> {
        let inner = self.call()?;
        let row = inner.requests.get(&request_id).cloned().ok_or_else(|| err(Code::NotFound, "history request not found (expired)"))?;
        inner.require_member(device_id, row.group_id)?;
        Ok(inner.request_msg(request_id, &row, device_id, inner.status_of(&row, device_id)))
    }

    async fn list_history_requests(&self, device_id: Uuid, group_id: Uuid) -> Result<Vec<HistoryRequest>, ApiError> {
        let inner = self.call()?;
        inner.require_member(device_id, group_id)?;
        let abandoned_before = inner.now_ms - CLAIM_TAKEOVER_MS;
        Ok(inner
            .requests
            .iter()
            .filter(|(id, r)| {
                r.group_id == group_id
                    && r.completed_at.is_none()
                    && r.claimed_at.is_none_or(|t| t < abandoned_before)
                    && !(r.from_seq == 1 && r.object_id.is_none() && inner.covered_by_older(group_id, r.to_seq, r.created_at, **id))
            })
            .map(|(id, r)| inner.request_msg(*id, r, device_id, HistoryStatus::Open))
            .collect())
    }

    async fn claim_history(&self, device_id: Uuid, request_id: Uuid) -> Result<HistoryRequest, ApiError> {
        let mut inner = self.call()?;
        let request = inner
            .requests
            .get(&request_id)
            .filter(|r| r.completed_at.is_none())
            .cloned()
            .ok_or_else(|| err(Code::NotFound, "history request not found (completed or expired)"))?;
        let role = inner.require_member(device_id, request.group_id)?;
        if request.requester_device == device_id {
            return Err(err(Code::InvalidArgument, "a device does not answer its own request"));
        }
        // Serving history puts rows into the log: a role that cannot write
        // does not answer a request. Its devices still count as holders,
        // so a request only they could answer stays open.
        if role == Role::Viewer {
            return Err(err(Code::PermissionDenied, "a viewer does not serve history"));
        }
        if !inner.is_holder(request.group_id, device_id) {
            return Err(err(Code::PermissionDenied, "the calling device does not hold the group"));
        }
        let now = inner.now_ms;
        let takeover = now - CLAIM_TAKEOVER_MS;
        let row = inner.requests.get_mut(&request_id).expect("read above");
        // `claim_request`: unclaimed, already the caller's, or abandoned.
        if row.claimed_by.is_none() || row.claimed_by == Some(device_id) || row.claimed_at.is_some_and(|t| t < takeover) {
            row.claimed_by = Some(device_id);
            row.claimed_at = Some(now);
            let row = row.clone();
            Ok(inner.request_msg(request_id, &row, device_id, HistoryStatus::Claimed))
        } else {
            let row = row.clone();
            Ok(inner.request_msg(request_id, &row, device_id, inner.status_of(&row, device_id)))
        }
    }

    async fn push_history(&self, device_id: Uuid, request_id: Uuid, entries: Vec<Entry>, complete: bool) -> Result<PushHistoryResult, ApiError> {
        let mut inner = self.call()?;
        let request = inner
            .requests
            .get(&request_id)
            .filter(|r| r.completed_at.is_none())
            .cloned()
            .ok_or_else(|| err(Code::NotFound, "history request not found (completed or expired)"))?;
        if inner.require_member(device_id, request.group_id)? == Role::Viewer {
            return Err(err(Code::PermissionDenied, "a viewer does not serve history"));
        }
        if request.claimed_by != Some(device_id) {
            return Err(err(Code::PermissionDenied, "the calling device does not hold the claim"));
        }
        let mut last = i64::MIN;
        for e in &entries {
            if e.seq <= last {
                return Err(err(Code::InvalidArgument, "entries: oldest first, strictly ascending"));
            }
            last = e.seq;
            if e.seq < request.from_seq || e.seq > request.to_seq {
                return Err(err(Code::InvalidArgument, format!("entry {}: seq {} outside [{}, {}]", e.id, e.seq, request.from_seq, request.to_seq)));
            }
            if let Some(object_id) = request.object_id
                && e.id != object_id
            {
                return Err(err(Code::InvalidArgument, format!("entry {}: the request is for object {object_id}", e.id)));
            }
            match (&e.value, e.deleted) {
                (Some(v), _) if v.len() > MAX_VALUE_BYTES => return Err(err(Code::InvalidArgument, format!("entry {}: value over 1 MiB", e.id))),
                (None, false) => return Err(err(Code::InvalidArgument, format!("entry {}: a live object has a value", e.id))),
                _ => {}
            }
        }
        let head = inner.head(request.group_id);
        let now = inner.now_ms;
        let (mut inserted, mut skipped) = (0, 0);
        for e in &entries {
            if e.seq > head.head_seq {
                return Err(err(Code::InvalidArgument, format!("entry {}: seq {} above the head", e.id, e.seq)));
            }
            match inner.objects.entry((request.group_id, e.id)) {
                std::collections::btree_map::Entry::Occupied(_) => skipped += 1,
                std::collections::btree_map::Entry::Vacant(slot) => {
                    slot.insert(Object { value: if e.deleted { None } else { e.value.clone() }, seq: e.seq, deleted: e.deleted, uploaded_at: now });
                    inserted += 1;
                }
            }
        }
        // Complete is the whole range, whatever the last entry's seq; the
        // row stays, marked, for the requester to read.
        let through_seq = if complete { request.to_seq } else { entries.last().map_or(request.through_seq, |e| e.seq) };
        let row = inner.requests.get_mut(&request_id).expect("read above");
        row.through_seq = row.through_seq.max(through_seq);
        if complete {
            row.completed_at = Some(now);
        }
        inner.wake(request.requester_device, Wakeup::HistoryReady { request_id, through_seq, complete });
        if complete && request.from_seq == 1 && request.object_id.is_none() {
            // The witness, and the whole-range requests this one covers
            // complete with it: one upload serves them all.
            let head = inner.heads.entry(request.group_id).or_default();
            head.restored_through_seq = head.restored_through_seq.max(request.to_seq);
            head.restored_at = Some(now);
            let covered: Vec<(Uuid, Uuid, i64)> = inner
                .requests
                .iter()
                .filter(|(id, r)| **id != request_id && r.group_id == request.group_id && r.completed_at.is_none() && r.from_seq == 1 && r.object_id.is_none() && r.to_seq <= request.to_seq)
                .map(|(id, r)| (*id, r.requester_device, r.to_seq))
                .collect();
            for (id, requester, to_seq) in covered {
                let r = inner.requests.get_mut(&id).expect("listed above");
                r.through_seq = to_seq;
                r.completed_at = Some(now);
                inner.wake(requester, Wakeup::HistoryReady { request_id: id, through_seq: to_seq, complete: true });
            }
        }
        Ok(PushHistoryResult { inserted, skipped, through_seq, complete })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::harness::block_on;

    fn live(id: u128, base_seq: i64) -> PushEntry {
        PushEntry { id: Uuid::from_u128(id), value: Some(vec![id as u8]), base_seq, deleted: false }
    }

    #[test]
    fn the_push_rules_of_the_plan() {
        let m = RelayModel::new([1; 32]);
        let (g, u, d, d2) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3), Uuid::from_u128(4));
        m.register_device(d, u);
        m.register_device(d2, u);
        m.add_member(g, u, Role::Member);
        assert_eq!(block_on(m.push_objects(d, g, vec![live(10, 0)], false)).unwrap(), PushResult::BehindFloor { evicted_through_seq: 0 }, "no row: not a holder");
        block_on(m.ack_seq(d, g, 0)).unwrap();
        let r = block_on(m.push_objects(d, g, vec![live(10, 0), live(11, 0)], false)).unwrap();
        assert!(matches!(r, PushResult::Accepted { ref accepted, head_seq: 2, .. } if accepted.len() == 2));
        let r = block_on(m.push_objects(d, g, vec![live(10, 0)], false)).unwrap();
        assert!(matches!(r, PushResult::Accepted { ref conflicts, head_seq: 2, .. } if conflicts.len() == 1 && conflicts[0].current.seq == 1), "a stale base conflicts");
        let r = block_on(m.push_objects(d, g, vec![PushEntry { id: Uuid::from_u128(10), value: None, base_seq: 1, deleted: true }], false)).unwrap();
        assert!(matches!(r, PushResult::Accepted { head_seq: 3, .. }));
        assert_eq!(m.take_wakeups(d2).len(), 2, "the other device is woken per push that wrote");
        assert!(m.take_wakeups(d).is_empty(), "never the writer");
        let r = block_on(m.push_objects(d, g, vec![live(12, 0)], true)).unwrap();
        assert!(matches!(r, PushResult::Accepted { head_seq: 4, .. }), "a quiet push advances the head");
        assert!(m.take_wakeups(d2).is_empty(), "and wakes nobody");
        assert_eq!(m.quiet_pushes(), vec![vec![Uuid::from_u128(12)]]);
        let page = block_on(m.pull_changes(d, g, 0, 0)).unwrap();
        assert_eq!(page.entries.iter().map(|e| (e.seq, e.deleted)).collect::<Vec<_>>(), vec![(2, false), (3, true), (4, false)]);
        assert_eq!(block_on(m.ack_seq(d, g, 5)).unwrap_err().code, Code::FailedPrecondition, "above the head");
        block_on(m.ack_seq(d, g, 4)).unwrap();
        assert_eq!(block_on(m.ack_seq(d, g, 2)).unwrap_err().code, Code::FailedPrecondition, "backwards");
        assert_eq!(block_on(m.ack_seq(d2, g, 3)).unwrap_err().code, Code::FailedPrecondition, "a first ack above 0");
    }

    #[test]
    fn an_object_is_its_group_and_its_id() {
        let m = RelayModel::new([1; 32]);
        let (g, h, u, v, d, e) = (Uuid::from_u128(1), Uuid::from_u128(9), Uuid::from_u128(2), Uuid::from_u128(5), Uuid::from_u128(3), Uuid::from_u128(4));
        m.register_device(d, u);
        m.register_device(e, v);
        m.add_member(g, u, Role::Member);
        m.add_member(h, v, Role::Member);
        block_on(m.ack_seq(d, g, 0)).unwrap();
        block_on(m.ack_seq(e, h, 0)).unwrap();
        // Someone who knows a group's object ids writes them in a group of
        // their own: two objects, and the first group's writes go on.
        block_on(m.push_objects(d, g, vec![live(10, 0)], false)).unwrap();
        let r = block_on(m.push_objects(e, h, vec![live(10, 0), live(11, 0)], false)).unwrap();
        assert!(matches!(r, PushResult::Accepted { ref accepted, ref conflicts, head_seq: 2 } if accepted.len() == 2 && conflicts.is_empty()), "{r:?}");
        let r = block_on(m.push_objects(d, g, vec![live(10, 1), live(11, 0)], false)).unwrap();
        assert!(matches!(r, PushResult::Accepted { ref accepted, ref conflicts, head_seq: 3 } if accepted.len() == 2 && conflicts.is_empty()), "the edit and the create both go: {r:?}");
        assert_eq!(m.log(g).iter().map(|row| row.seq).collect::<Vec<_>>(), vec![2, 3]);
        assert_eq!(m.log(h).iter().map(|row| row.seq).collect::<Vec<_>>(), vec![1, 2]);
        m.purge_group(h);
        assert_eq!(m.log(g).len(), 2, "one group's purge leaves the other's rows");
    }

    #[test]
    fn a_viewer_serves_no_history() {
        let m = RelayModel::new([1; 32]);
        let (g, u, v, d, viewer) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(7), Uuid::from_u128(3), Uuid::from_u128(4));
        m.register_device(d, u);
        m.register_device(viewer, v);
        m.add_member(g, u, Role::Member);
        m.add_member(g, v, Role::Viewer);
        for device in [d, viewer] {
            block_on(m.ack_seq(device, g, 0)).unwrap();
        }
        block_on(m.push_objects(d, g, vec![live(10, 0)], false)).unwrap();
        for device in [d, viewer] {
            block_on(m.ack_seq(device, g, 1)).unwrap();
        }
        m.evict();
        let d3 = Uuid::from_u128(5);
        m.register_device(d3, u);
        block_on(m.ack_seq(d3, g, 0)).unwrap();
        let req = block_on(m.request_history(d3, g, 1, 1, None)).unwrap();
        // The viewer holds the rows and the group's key, so it could seal
        // anything it liked as the group's history: it is not let to.
        assert_eq!(block_on(m.claim_history(viewer, req.id)).unwrap_err().code, Code::PermissionDenied);
        assert_eq!(block_on(m.push_history(viewer, req.id, vec![Entry { id: Uuid::from_u128(10), value: Some(vec![66]), seq: 1, deleted: false }], true)).unwrap_err().code, Code::PermissionDenied);
        assert!(m.log(g).is_empty(), "nothing went into the log");
        assert_eq!(block_on(m.claim_history(d, req.id)).unwrap().status, HistoryStatus::Claimed, "a holder that writes answers it");
        // Made a viewer after it claimed, a device pushes nothing either.
        m.add_member(g, u, Role::Viewer);
        assert_eq!(block_on(m.push_history(d, req.id, vec![], true)).unwrap_err().code, Code::PermissionDenied);
    }

    #[test]
    fn eviction_by_ack_and_by_age_moves_the_floor_and_drops_stale_devices() {
        let m = RelayModel::new([1; 32]);
        let (g, u, d, d2) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3), Uuid::from_u128(4));
        m.register_device(d, u);
        m.register_device(d2, u);
        m.add_member(g, u, Role::Admin);
        block_on(m.ack_seq(d, g, 0)).unwrap();
        block_on(m.ack_seq(d2, g, 0)).unwrap();
        block_on(m.push_objects(d, g, vec![live(10, 0), live(11, 0)], false)).unwrap();
        block_on(m.ack_seq(d, g, 2)).unwrap();
        m.evict();
        assert_eq!(m.head(g), (2, 0), "d2 has not acked: nothing goes by ack");
        block_on(m.ack_seq(d2, g, 1)).unwrap();
        m.evict();
        assert_eq!(m.head(g), (2, 1));
        assert_eq!(m.log(g).len(), 1);
        m.advance(WINDOW_MS + 1);
        block_on(m.push_objects(d, g, vec![live(12, 0)], false)).unwrap();
        m.evict();
        assert_eq!(m.head(g), (3, 2), "the old row went by age; the new one stays");
        assert_eq!(m.ack(g, d2), None, "d2 was below the floor and silent for the window: gone");
        assert_eq!(m.ack(g, d), Some(2), "d is at the floor: it holds the group");
    }

    #[test]
    fn history_requests_need_a_holder_and_only_the_claimer_pushes() {
        let m = RelayModel::new([1; 32]);
        let (g, u, d, d2) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3), Uuid::from_u128(4));
        m.register_device(d, u);
        m.register_device(d2, u);
        m.add_member(g, u, Role::Member);
        block_on(m.ack_seq(d, g, 0)).unwrap();
        block_on(m.push_objects(d, g, vec![live(10, 0)], false)).unwrap();
        block_on(m.ack_seq(d, g, 1)).unwrap();
        block_on(m.ack_seq(d2, g, 0)).unwrap();
        m.evict();
        assert_eq!(m.head(g), (1, 0), "d2 at 0 pins the minimum");
        block_on(m.ack_seq(d2, g, 1)).unwrap();
        m.evict();
        assert_eq!(m.head(g), (1, 1));
        // A third device joins: nothing in the window, d and d2 hold.
        let d3 = Uuid::from_u128(5);
        m.register_device(d3, u);
        block_on(m.ack_seq(d3, g, 0)).unwrap();
        let req = block_on(m.request_history(d3, g, 1, 1, None)).unwrap();
        assert_eq!(req.status, HistoryStatus::Open);
        assert_eq!(m.take_wakeups(d), vec![Wakeup::HistoryRequested { request_id: req.id, group_id: g }]);
        assert_eq!(block_on(m.claim_history(d3, req.id)).unwrap_err().code, Code::InvalidArgument, "not its own");
        assert_eq!(block_on(m.claim_history(d, req.id)).unwrap().status, HistoryStatus::Claimed);
        let again = block_on(m.claim_history(d, req.id)).unwrap();
        assert_eq!((again.status, again.claimed_by), (HistoryStatus::Claimed, Some(d)), "the claimer again, as after a lost answer");
        let lost = block_on(m.claim_history(d2, req.id)).unwrap();
        assert_eq!((lost.status, lost.claimed_by), (HistoryStatus::Taken, None), "the claimer is named only to itself");
        assert_eq!(block_on(m.push_history(d2, req.id, vec![], true)).unwrap_err().code, Code::PermissionDenied);
        let r = block_on(m.push_history(d, req.id, vec![Entry { id: Uuid::from_u128(10), value: Some(vec![10]), seq: 1, deleted: false }], true)).unwrap();
        assert_eq!((r.inserted, r.skipped, r.through_seq), (1, 0, 1));
        assert_eq!(m.take_wakeups(d3), vec![Wakeup::HistoryReady { request_id: req.id, through_seq: 1, complete: true }]);
        assert_eq!(m.open_requests(g), 0);
        assert_eq!(m.log(g).len(), 1, "restored at its seq");
        let none = block_on(m.request_history(Uuid::from_u128(6), g, 1, 1, None));
        assert_eq!(none.unwrap_err().code, Code::PermissionDenied, "an unknown device");
    }
}
