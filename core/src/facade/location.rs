//! Live location through the facade (`docs/01-deappje/08-map.md`, "Live
//! location"): a phone shares its position in a group for a set time, the
//! shell hands the core every fix, the core decides which are written
//! (`crate::location`), and every device of the group shows the positions
//! of the members who share. A position is a `location` object (type 81)
//! like any other value, pushed `quiet` so nobody is woken for it.
//!
//! What this device shares and until when is its own, kept beside the
//! store under `l/<group>` and never synced: the notice and the fixes are
//! the sharing phone's, and another device of the same person neither
//! shows the notice nor writes. It ends by a tombstone, from
//! `stop_sharing`, the first fix after `until` or the first sync after
//! it; a device that finds a position more than an hour past its end
//! deletes it, whoever's it is (L5).

use std::collections::BTreeMap;

use uuid::Uuid;

use super::{Core, CoreError, Inner};
use crate::ids;
use crate::location::{self, LiveLocation, MAX_SHARE_MS, SHARE_SLACK_MS};
use crate::schema::{Document, Meta, Object as _, ObjectType};
use crate::shell::Storage;
use crate::store::{Op, Phase};
use crate::sync::read_plain;
use crate::types::{Geo, Location};

/// A group this device shares its position in.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct LocationSharing {
    /// The group.
    pub group_id: Uuid,
    /// When sharing ends there, milliseconds since the epoch.
    pub until_ms: i64,
}

/// What one fix did.
#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct LocationFixReport {
    /// The groups the fix was written to: a sync sends it.
    pub written: Vec<Uuid>,
    /// The groups whose sharing had reached its end: the position's
    /// tombstone waits for the next sync, and the notice for them goes.
    /// With `sharing` empty the shell stops asking for fixes.
    pub ended: Vec<Uuid>,
}

fn sharing_path(group_id: Uuid) -> String {
    format!("l/{group_id}")
}

impl Inner {
    /// What this device shares, by group, as the storage keeps it: the
    /// end as eight bytes.
    pub(super) fn load_sharing(storage: &dyn Storage) -> BTreeMap<Uuid, i64> {
        let mut sharing = BTreeMap::new();
        for key in storage.keys("l/".to_owned()) {
            let Some(group_id) = key.strip_prefix("l/").and_then(|s| s.parse::<Uuid>().ok()) else { continue };
            if let Some(until) = storage.get(key.clone()).and_then(|b| <[u8; 8]>::try_from(b).ok()).map(i64::from_be_bytes) {
                sharing.insert(group_id, until);
            }
        }
        sharing
    }

    fn set_sharing(&mut self, group_id: Uuid, until_ms: i64) {
        if self.sharing.insert(group_id, until_ms) != Some(until_ms) {
            self.storage.put(sharing_path(group_id), until_ms.to_be_bytes().to_vec());
        }
    }

    /// Forgets that this device shares in the group, and nothing else.
    pub(super) fn forget_sharing(&mut self, group_id: Uuid) {
        if self.sharing.remove(&group_id).is_some() {
            self.storage.delete(sharing_path(group_id));
        }
    }

    /// A member's position in a group as this device holds it, its own
    /// write waiting or not; none when there is none, it is deleted, or it
    /// does not open.
    fn position(&self, group_id: Uuid, user_id: Uuid) -> Option<Document<Location>> {
        let plain = read_plain(&self.store, &self.keyring, group_id, ids::location(group_id, user_id)).ok()??;
        Document::<Location>::decode(&plain).ok()
    }

    /// Writes the user's position in a group, into the outbox: the first
    /// time a create (an un-delete after a share that ended), then an edit
    /// that replaces it whole. A position is replaced by every fix, so
    /// nothing of a newer writer's is kept: the old-reader rule of
    /// `edit_object` has nothing to save here.
    fn write_position(&mut self, group_id: Uuid, user: Uuid, body: Location) -> Result<(), CoreError> {
        let id = ids::location(group_id, user);
        let now = self.now();
        let authored_at = self.position(group_id, user).map_or(now, |d| d.meta.authored_at);
        let doc = Document { meta: Meta { parent_id: None, author: user, authored_at, edited_at: now.max(authored_at) }, body };
        doc.validate().map_err(|e| CoreError::Invalid { reason: e.to_string() })?;
        let editable = match self.store.pending(group_id, id).map(|p| &p.op) {
            Some(Op::Create { .. } | Op::Edit { .. }) => true,
            Some(Op::Delete { .. }) => false,
            None => self.store.row(group_id, id).is_some_and(|r| !r.deleted),
        };
        if editable {
            self.syncer().edit(group_id, id, doc.encode())?;
        } else {
            self.store.ensure(group_id);
            self.syncer().create(group_id, id, ObjectType::Location, doc.encode())?;
        }
        Ok(())
    }

    /// Ends this device's sharing in a group: the record goes, and the
    /// user's position with it (a tombstone, pushed quiet at the next
    /// sync; a position not pushed yet is withdrawn). A viewer has nothing
    /// to take down: the relay never took its writes. Whether a position
    /// went.
    pub(super) fn end_sharing(&mut self, group_id: Uuid) -> Result<bool, CoreError> {
        self.forget_sharing(group_id);
        let Some(user) = self.user_id else { return Ok(false) };
        if self.may_write(group_id).is_err() || self.position(group_id, user).is_none() {
            return Ok(false);
        }
        self.syncer().delete(group_id, ids::location(group_id, user))?;
        Ok(true)
    }

    /// A group's turn in a sync, before its log: this device's sharing in
    /// it ends once its end has come, so the tombstone goes in this sync.
    /// Whether it ended.
    pub(super) fn end_sharing_if_due(&mut self, group_id: Uuid) -> Result<bool, CoreError> {
        match self.sharing.get(&group_id) {
            Some(until) if self.now() >= *until => self.end_sharing(group_id).map(|_| true),
            _ => Ok(false),
        }
    }

    /// The positions of a group more than an hour past their end, deleted
    /// by this device, the first to notice (L5): a phone that died while
    /// it shared leaves nothing in anyone's store. Not by a viewer, which
    /// writes nothing, and not before the device holds the group. A
    /// position this device is writing is its own sharing's to end. How
    /// many went.
    pub(super) fn sweep_positions(&mut self, group_id: Uuid) -> Result<u32, CoreError> {
        let Some(group) = self.store.group(group_id) else { return Ok(0) };
        if group.phase != Phase::Holder || self.may_write(group_id).is_err() {
            return Ok(0);
        }
        let now = self.now();
        let candidates: Vec<Uuid> = group.rows.iter().filter(|(id, r)| !r.deleted && r.object_type == Some(ObjectType::Location) && !group.outbox.contains_key(id)).map(|(id, _)| *id).collect();
        let mut swept = 0;
        for id in candidates {
            let Ok(Some(plain)) = read_plain(&self.store, &self.keyring, group_id, id) else { continue };
            if Document::<Location>::decode(&plain).is_ok_and(|doc| location::stale(&doc.body, now)) {
                self.syncer().delete(group_id, id)?;
                swept += 1;
            }
        }
        Ok(swept)
    }

    /// Whether an object is a position: what the object calls refuse to
    /// write, since only its member's sharing does.
    pub(super) fn is_position(&self, group_id: Uuid, id: Uuid) -> bool {
        self.store.row(group_id, id).is_some_and(|r| r.object_type == Some(ObjectType::Location))
    }
}

#[cfg_attr(not(target_arch = "wasm32"), uniffi::export)]
impl Core {
    /// Starts sharing this device's position in a group until `until_ms`
    /// (the person picks 15 minutes, an hour or 8 hours; there is no
    /// sharing without an end). Nothing is written yet: the first
    /// `location_fix` writes the position. Sharing again while it is on
    /// moves the end, and a position already written takes the new end at
    /// once. `Invalid` for an end that is not ahead or more than 8 hours
    /// away; `Forbidden` for a viewer; `NoKey` before the device holds the
    /// group's key.
    pub async fn share_location(&self, group_id: Uuid, until_ms: i64) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        let user = inner.user()?;
        inner.may_write(group_id)?;
        if !inner.keyring.holds(group_id) {
            return Err(CoreError::NoKey { group_id });
        }
        let now = inner.now();
        if until_ms <= now {
            return Err(CoreError::Invalid { reason: "sharing ends at a time still to come".into() });
        }
        if until_ms > now + MAX_SHARE_MS + SHARE_SLACK_MS {
            return Err(CoreError::Invalid { reason: "sharing lasts at most 8 hours".into() });
        }
        inner.set_sharing(group_id, until_ms);
        match inner.position(group_id, user) {
            // A position from a share that ended and was not taken down
            // yet is not where the person is: it goes, and the first fix
            // writes the new one.
            Some(doc) if location::ended(&doc.body, now) => {
                inner.syncer().delete(group_id, ids::location(group_id, user))?;
            }
            // A still phone writes nothing, so the members would otherwise
            // see the old end until the person moves.
            Some(doc) if doc.body.until != until_ms => inner.write_position(group_id, user, Location { until: until_ms, ..doc.body })?,
            _ => {}
        }
        Ok(())
    }

    /// Stops sharing this device's position in a group: the position is
    /// deleted for everyone at the next sync. Nothing when it does not
    /// share there.
    pub async fn stop_sharing(&self, group_id: Uuid) -> Result<(), CoreError> {
        self.inner.lock().await.end_sharing(group_id)?;
        Ok(())
    }

    /// A fix from the phone's positioning, taken at `at_ms`: `lat` and
    /// `lng` in degrees, `accuracy_m` how far off it may be. The shell
    /// hands over every fix while `sharing` is not empty, in the
    /// background too; the core decides, per group shared in, whether it
    /// is written: the first fix of a share always, then at most once a
    /// minute and only 50 metres or more from the position last written,
    /// so a phone that stands still writes nothing. A fix at or after a
    /// share's end ends it instead. `Invalid` for a position off the map
    /// or an accuracy that is not a distance.
    pub async fn location_fix(&self, lat: f64, lng: f64, accuracy_m: f64, at_ms: i64) -> Result<LocationFixReport, CoreError> {
        let mut inner = self.inner.lock().await;
        let user = inner.user()?;
        let fix = Geo { lat, lng };
        Location { geo: Some(fix.clone()), accuracy_m, recorded_at: at_ms, until: at_ms }.validate().map_err(|e| CoreError::Invalid { reason: e.to_string() })?;
        let now = inner.now();
        let mut report = LocationFixReport::default();
        let shared: Vec<(Uuid, i64)> = inner.sharing.iter().map(|(g, until)| (*g, *until)).collect();
        for (group_id, until) in shared {
            if now >= until || at_ms >= until {
                inner.end_sharing(group_id)?;
                report.ended.push(group_id);
                continue;
            }
            if inner.may_write(group_id).is_err() {
                // A member made a viewer while sharing: nothing it writes
                // would be taken.
                inner.forget_sharing(group_id);
                report.ended.push(group_id);
                continue;
            }
            let last = inner.position(group_id, user).filter(|d| !location::ended(&d.body, now));
            let last = last.as_ref().and_then(|d| Some((d.body.geo.as_ref()?, d.body.recorded_at)));
            if location::due(last, &fix, at_ms) {
                inner.write_position(group_id, user, Location { geo: Some(fix.clone()), accuracy_m, recorded_at: at_ms, until })?;
                report.written.push(group_id);
            }
        }
        Ok(report)
    }

    /// The groups this device shares its position in, and until when:
    /// what the notice on every screen says, with a way to stop. A share
    /// whose end has come is not in it, whether or not a fix or a sync
    /// has taken its position down yet.
    pub async fn sharing(&self) -> Vec<LocationSharing> {
        let inner = self.inner.lock().await;
        let now = inner.now();
        inner.sharing.iter().filter(|(_, until)| **until > now).map(|(group_id, until)| LocationSharing { group_id: *group_id, until_ms: *until }).collect()
    }

    /// The positions to show on a group's map now: whose, where, how old
    /// and until when, the signed-in user's own among them (`mine`). Never
    /// one past its end; a position is only ever its member's (one under
    /// another member's id is left out). A device gets the others' at its
    /// syncs: their pushes wake nobody.
    pub async fn live_locations(&self, group_id: Uuid) -> Vec<LiveLocation> {
        let inner = self.inner.lock().await;
        let Some(group) = inner.store.group(group_id) else { return Vec::new() };
        let positions = group.rows.iter().filter(|(_, r)| r.object_type == Some(ObjectType::Location)).filter_map(|(id, _)| {
            let plain = read_plain(&inner.store, &inner.keyring, group_id, *id).ok()??;
            Some((*id, Document::<Location>::decode(&plain).ok()?))
        });
        location::live(group_id, positions, inner.user_id, inner.now())
    }
}
