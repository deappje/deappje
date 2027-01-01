//! What a screen shows that no object holds: the derivations
//! (`docs/01-deappje/07-shells.md`, "The rule that keeps three shells one
//! app"). Each is a pure function over what the device holds, in its own
//! module; here they are `Core`'s methods, so every shell gets the same
//! answer through its bindings and none computes one itself. They answer
//! from what the device holds, without the server; `approve_pairing`, the
//! holder's half of a scan, is the one that calls it.

use uuid::Uuid;

use super::{Core, CoreError, Inner, ObjectView, PendingRequestView};
use crate::calendar::CalendarEntry;
use crate::civil::{DAY_MS, Date};
use crate::export::{ExportBundle, GroupData, Origin};
use crate::keyring::Shared;
use crate::keys::KeyExchange;
use crate::money::{ExpenseShare, PoolBalances};
use crate::pairing::{PairingCode, PairingError};
use crate::polls::PollTally;
use crate::shell::{DeviceKeyExt as _, Storage};
use crate::store::Phase;
use crate::timeline::{TimelineEntry, TimelineKind};
use crate::unread::{GroupSection, GroupUnread, Seen};

fn invalid(reason: &str) -> CoreError {
    CoreError::Invalid { reason: reason.to_owned() }
}

fn seen_path(group_id: Uuid) -> String {
    format!("u/{group_id}")
}

/// The unread counts' memory: one record per group in the device's
/// storage (`u/<group>`), beside the store and never synced.
impl Inner {
    pub(super) fn load_seen(storage: &dyn Storage) -> std::collections::BTreeMap<Uuid, Seen> {
        let mut seen = std::collections::BTreeMap::new();
        for key in storage.keys("u/".to_owned()) {
            let Some(group_id) = key.strip_prefix("u/").and_then(|s| s.parse::<Uuid>().ok()) else { continue };
            if let Some(record) = storage.get(key.clone()).and_then(|b| Seen::decode(&b)) {
                seen.insert(group_id, record);
            }
        }
        seen
    }

    fn save_seen(&self, group_id: Uuid) {
        if let Some(seen) = self.seen.get(&group_id) {
            self.storage.put(seen_path(group_id), seen.encode());
        }
    }

    pub(super) fn forget_seen(&mut self, group_id: Uuid) {
        if self.seen.remove(&group_id).is_some() {
            self.storage.delete(seen_path(group_id));
        }
    }

    /// The last seq of the group's log this device has: what "seen" marks.
    fn head_of(&self, group_id: Uuid) -> i64 {
        self.store.group(group_id).map_or(0, |g| g.rows.values().map(|r| r.seq).max().unwrap_or(0).max(g.acked_seq))
    }

    /// After a sync, and at open: a group the device holds gets its
    /// markers, all of it seen, the first time it is a holder; the own
    /// writes remembered for it are brought in step with its rows.
    pub(super) fn settle_seen(&mut self, group_id: Uuid) {
        let Some(group) = self.store.group(group_id) else { return };
        match self.seen.get(&group_id) {
            None if group.phase == Phase::Holder => {
                let head = self.head_of(group_id);
                self.seen.insert(group_id, Seen::all_at(head));
            }
            None => return,
            Some(before) => {
                let mut after = before.clone();
                after.prune(|id| group.rows.get(&id).filter(|r| !r.deleted).map(|r| r.seq));
                if after == *before {
                    return;
                }
                self.seen.insert(group_id, after);
            }
        }
        self.save_seen(group_id);
    }

    /// The server accepted this device's write of `id` at `seq`: not news
    /// to the one who wrote it. Only an edit, or a write to another's
    /// object, needs remembering: one's own new object never counts.
    pub(super) fn own_write(&mut self, group_id: Uuid, id: Uuid, seq: i64) {
        let Some(view) = self.view(group_id, id) else { return };
        if Some(view.author) == self.user_id && view.edited_at_ms <= view.authored_at_ms {
            return;
        }
        if let Some(seen) = self.seen.get_mut(&group_id) {
            seen.wrote(id, seq);
            self.save_seen(group_id);
        }
    }

    /// The objects that can count as unread, with the parents that say
    /// which section they are in: the rows above the lowest marker, opened,
    /// and their ancestors.
    fn views_above(&self, group_id: Uuid, seq: i64) -> Vec<ObjectView> {
        let Some(group) = self.store.group(group_id) else { return Vec::new() };
        let mut ids: std::collections::BTreeSet<Uuid> = group.rows.iter().filter(|(_, r)| !r.deleted && r.seq > seq).map(|(id, _)| *id).collect();
        let mut todo: Vec<Uuid> = ids.iter().copied().collect();
        while let Some(id) = todo.pop() {
            if let Some(parent) = group.rows.get(&id).and_then(|r| r.parent_id)
                && group.rows.contains_key(&parent)
                && ids.insert(parent)
            {
                todo.push(parent);
            }
        }
        ids.into_iter().filter_map(|id| self.view(group_id, id)).collect()
    }

    /// A group as the export takes it: every object the device can open
    /// and every note's text.
    fn export_data(&mut self, group_id: Uuid) -> GroupData {
        let objects = self.views(group_id);
        let mut notes = std::collections::BTreeMap::new();
        for note in objects.iter().filter(|o| matches!(o.body, super::ObjectBody::Note(_))) {
            if let Ok(doc) = self.syncer().open_note(group_id, note.id) {
                notes.insert(note.id, doc.text());
            }
        }
        GroupData { group_id, parent_group_id: self.parents.get(&group_id).copied(), objects, notes }
    }

    fn export_origin(&self) -> Origin {
        Origin { exported_at_ms: self.now(), user_id: self.user_id, device_id: self.device_id, fingerprint: crate::trust::fingerprint(&self.device_key.public_key()) }
    }

    fn unread_of(&self, group_id: Uuid) -> GroupUnread {
        match self.seen.get(&group_id) {
            Some(seen) => crate::unread::count(group_id, &self.views_above(group_id, seen.lowest()), self.user_id, Some(seen)),
            None => GroupUnread::none(group_id),
        }
    }
}

#[cfg_attr(not(target_arch = "wasm32"), uniffi::export)]
impl Core {
    // ---- The timeline ----

    /// A group's timeline, newest first: its posts, each with its photos,
    /// comments and reactions, interleaved with everything else that
    /// happened, folded per author, kind and parent within an hour
    /// ([`crate::timeline`]). A subgroup's entries come with its parent's
    /// when this device holds both; each entry names its group. `kinds`
    /// keeps only those kinds (the shell's filter; none named is every
    /// kind); `offset` and `limit` page through the list, a `limit` of 0
    /// being all of it.
    pub async fn timeline(&self, group_id: Uuid, kinds: Vec<TimelineKind>, offset: u32, limit: u32) -> Vec<TimelineEntry> {
        let inner = self.inner.lock().await;
        let groups: Vec<(Uuid, Vec<super::ObjectView>)> = inner.with_subgroups(group_id).into_iter().map(|g| (g, inner.views(g))).collect();
        crate::timeline::project(&groups, inner.user_id, &kinds, offset, limit)
    }

    // ---- The calendar ----

    /// A group's calendar over a range: its events and its members'
    /// birthdays, `yearly` expanded into one entry per year, by start
    /// ([`crate::calendar`]). The range is said twice, because the core
    /// knows no time zone: `first_day` and `last_day` are the local days
    /// the shell shows (`YYYY-MM-DD`, both inclusive), which all-day
    /// entries and birthdays are matched against; `from_ms` and `to_ms`
    /// are the instants those days begin and end at where the shell is
    /// (`to_ms` exclusive), which timed entries are matched against.
    /// `Invalid` when a day is not a date, the range runs backwards, or
    /// the instants are more than two days off the days.
    pub async fn calendar(&self, group_id: Uuid, first_day: String, last_day: String, from_ms: i64, to_ms: i64) -> Result<Vec<CalendarEntry>, CoreError> {
        let first = Date::parse(&first_day).ok_or_else(|| invalid("first_day is not a date (YYYY-MM-DD)"))?;
        let last = Date::parse(&last_day).ok_or_else(|| invalid("last_day is not a date (YYYY-MM-DD)"))?;
        if last < first || to_ms < from_ms {
            return Err(invalid("the range ends before it starts"));
        }
        if from_ms < first.to_ms() - 2 * DAY_MS || to_ms > last.to_ms() + 3 * DAY_MS {
            return Err(invalid("from_ms and to_ms are not the instants of the days named"));
        }
        let inner = self.inner.lock().await;
        Ok(crate::calendar::calendar(&inner.views(group_id), &crate::calendar::Range { first_day: first, last_day: last, from_ms, to_ms }))
    }

    // ---- Money ----

    /// Every expense pool of a group with its balances per currency, the
    /// payments that would settle it and whether it may be archived
    /// ([`crate::money`]): the general pool first, then the open pools,
    /// then the archived ones, each oldest first.
    pub async fn pool_balances(&self, group_id: Uuid) -> Vec<PoolBalances> {
        let inner = self.inner.lock().await;
        crate::money::all_pool_balances(group_id, &inner.views(group_id))
    }

    /// One pool's balances; none when the device holds no such pool.
    pub async fn balances(&self, group_id: Uuid, pool_id: Uuid) -> Option<PoolBalances> {
        let inner = self.inner.lock().await;
        crate::money::pool_balances(group_id, &inner.views(group_id), pool_id)
    }

    /// What each participant bears of an expense the device holds, in the
    /// order of its participants; empty when it holds no such expense.
    /// [`crate::money::split_expense`] answers the same for an expense
    /// that is still a form.
    pub async fn expense_shares(&self, group_id: Uuid, expense_id: Uuid) -> Vec<ExpenseShare> {
        match self.inner.lock().await.view(group_id, expense_id).map(|v| v.body) {
            Some(super::ObjectBody::Expense(expense)) => crate::money::split_expense(expense),
            _ => Vec::new(),
        }
    }

    // ---- Polls ----

    /// A poll's tally ([`crate::polls`]): its options in order, each with
    /// who said yes and maybe and the signed-in user's own answer, the
    /// options in the lead, and whether it has closed by this device's
    /// clock. The same for a `choice` and a `dates` poll; none when the
    /// device holds no such poll.
    pub async fn poll_tally(&self, group_id: Uuid, poll_id: Uuid) -> Option<PollTally> {
        let inner = self.inner.lock().await;
        crate::polls::tally(&inner.views(group_id), poll_id, inner.user_id, inner.now())
    }

    // ---- Unread ----

    /// What changed in a group since this device last looked, per section
    /// of the group's screen ([`crate::unread`]): the objects others made
    /// or changed above each section's marker. The markers are this
    /// device's own; a group it does not hold yet has nothing unread.
    pub async fn unread(&self, group_id: Uuid) -> GroupUnread {
        self.inner.lock().await.unread_of(group_id)
    }

    /// The unread counts of every group this device holds rows of, by
    /// group id: what the groups list shows beside each.
    pub async fn unread_counts(&self) -> Vec<GroupUnread> {
        let inner = self.inner.lock().await;
        inner.store.groups().into_iter().map(|g| inner.unread_of(g)).collect()
    }

    /// Marks a section of a group seen, or with no section the whole
    /// group: everything the device holds of it now is no longer unread.
    /// Kept in the device's storage; another device of the same user has
    /// its own markers.
    pub async fn mark_seen(&self, group_id: Uuid, section: Option<GroupSection>) {
        let mut inner = self.inner.lock().await;
        inner.settle_seen(group_id);
        let head = inner.head_of(group_id);
        if let Some(seen) = inner.seen.get_mut(&group_id) {
            seen.mark(section, head);
            inner.save_seen(group_id);
        }
    }

    // ---- Export ----

    /// Everything this device holds of one group, as a file a person can
    /// read without the app ([`crate::export`]): a ZIP archive with a page
    /// to read in any browser, the group's objects as JSON and its avatars
    /// and thumbnails as image files. Its subgroups are groups of their
    /// own and not in it. Asks the server nothing. `NoKey` when the device
    /// holds no key of the group.
    pub async fn export_group(&self, group_id: Uuid) -> Result<ExportBundle, CoreError> {
        let mut inner = self.inner.lock().await;
        if !inner.keyring.holds(group_id) || inner.store.group(group_id).is_none() {
            return Err(CoreError::NoKey { group_id });
        }
        let group = inner.export_data(group_id);
        Ok(crate::export::bundle(&[group], &inner.export_origin(), false))
    }

    /// Everything this device holds, every group it has a key of in one
    /// archive: the backup, since the server keeps nothing for long.
    pub async fn export_all(&self) -> ExportBundle {
        let mut inner = self.inner.lock().await;
        let ids: Vec<Uuid> = inner.store.groups().into_iter().filter(|g| inner.keyring.holds(*g)).collect();
        let groups: Vec<GroupData> = ids.into_iter().map(|g| inner.export_data(g)).collect();
        crate::export::bundle(&groups, &inner.export_origin(), true)
    }

    // ---- Pairing ----

    /// What this device's pairing QR says ([`crate::pairing`]): its id, the
    /// hash of its public key and its pairing secret, as text for the
    /// shell to draw. A holder scans it once the device has asked for keys
    /// (it asks at its first sync) and hands the text to
    /// [`Core::approve_pairing`]. The same at every call, for as long as
    /// the device is registered. It is shown, never sent: see the module.
    pub async fn pairing_code(&self) -> String {
        let mut inner = self.inner.lock().await;
        let secret = inner.ensure_pairing_secret();
        PairingCode::of(inner.device_id, &inner.device_key.public_key(), secret).text()
    }

    /// The holder's side of a scan (`02-device.md`, "By QR scan"): finds
    /// the open key requests of the device the scanned text names, checks
    /// that the public key each carries hashes to what the text says, and
    /// approves them all (one per group that device asked for and this
    /// one holds), every wrap sealed under the secret the text carries.
    /// Answers the requests approved. Nothing is approved on
    /// [`PairingError::Mismatch`]: the server offers another key than the
    /// device showed.
    pub async fn approve_pairing(&self, scanned: String) -> Result<Vec<PendingRequestView>, PairingError> {
        let code = PairingCode::parse(&scanned).ok_or(PairingError::NotACode)?;
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        let secrets = inner.invite_secrets();
        let pending = crate::keys::pending_requests_for(inner.device_id, &inner.connect, |invite_id| secrets.iter().find(|(id, _)| *id == invite_id).map(|(_, s)| s.clone())).await.map_err(CoreError::from)?;
        let theirs: Vec<crate::keys::PendingRequest> = pending.into_iter().filter(|p| p.request.device.id == code.device_id).collect();
        if theirs.is_empty() {
            return Err(PairingError::NoRequest { device_id: code.device_id });
        }
        if let Some(other) = theirs.iter().find(|p| !code.matches(&p.request.device.public_key)) {
            return Err(PairingError::Mismatch { device_id: code.device_id, shown: code.fingerprint(), offered: other.fingerprint.clone() });
        }
        let mut approved = Vec::new();
        for p in theirs {
            let roster = inner.holders_of_latest(p.request.group_id);
            let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
            kx.approve(&inner.connect, &p.request, Shared::Pairing { secret: &code.secret }, &roster).await.map_err(CoreError::from)?;
            inner.persist_trust(Some(p.request.group_id));
            approved.push(inner.pending_view(p, &secrets));
        }
        Ok(approved)
    }
}
