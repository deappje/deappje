//! The rotation after a member is gone (`docs/01-deappje/02-device.md`,
//! "Key rotation"): once a user is out of a group, one of the devices
//! that still hold its keys mints the next generation and wraps it for
//! the holders that remain, so what is written from then on is not the
//! leaver's to read. The server pushes a `rotate` wake-up to every
//! remaining holder, the shells answer every wake-up with `sync`, and a
//! browser gets none; so the rotation is `sync`'s, and a device finds out
//! that one is due by itself: it keeps, per group, who has held the key
//! generation it holds as the latest (`w/<group>`), and when one of them
//! is no longer in the member list, it rotates. Two holders that notice
//! at once both mint; the server takes one publisher per key id and the
//! other adopts (`KeyExchange::rotate`). A device removed by its own user
//! changes no membership and brings no rotation here: that is
//! `remove_device`'s answer and `rotate_keys`, a person's call.
//!
//! What the record holds, for the generation this device holds as the
//! latest: the **users** who have held it and the **devices** that have.
//!
//! - One this device minted: the members when it minted it, the devices
//!   the server listed as holders then, and every member and holder seen
//!   since.
//! - One it received: the users the wrapping device says have held it
//!   (the wrap's roster), that device itself, and every member and holder
//!   seen since.
//! - One it holds and was told nothing about (a record kept for the
//!   generation before): everyone and every device it knew under that
//!   one, and who is here now.
//!
//! A rotation is due when a user of the record is no longer a member, or
//! a device of it is no longer among the group's holders: a member who
//! left or was removed, a device its owner took off the account (it may
//! be one that was lost, and it still has every key it held), and the
//! device that wrapped the generation when it is gone. So a generation
//! minted by a member who then left, or while someone was still here who
//! has left since, is rotated away by whichever holder syncs next, and
//! not only by the device that minted it.
//!
//! A rotation that could not be published (the next key id is taken by
//! wraps this device cannot open, and the one after it is refused too)
//! leaves the record as it was and is an error of the sync: it is due
//! again at the next one, and is never taken for done.

use std::collections::{BTreeMap, BTreeSet};

use uuid::Uuid;

use super::offline::unanswered;
use super::{CoreError, Inner};
use crate::api::Code;
use crate::keys::{KeyEvent, KeyExchange};

fn generation_path(group_id: Uuid) -> String {
    format!("w/{group_id}")
}

/// Who has held a generation.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct Holders {
    /// The users.
    pub(super) users: BTreeSet<Uuid>,
    /// The devices.
    pub(super) devices: BTreeSet<Uuid>,
}

/// The record under `w/<group>`: the key generation as four bytes, how
/// many users follow as four, then sixteen per user and sixteen per
/// device. As it was kept before 2027-01-01 (the generation, then sixteen
/// per user) it is read with no device known.
fn encode(key_id: u32, holders: &Holders) -> Vec<u8> {
    let mut out = key_id.to_be_bytes().to_vec();
    out.extend_from_slice(&(holders.users.len() as u32).to_be_bytes());
    for id in holders.users.iter().chain(&holders.devices) {
        out.extend_from_slice(id.as_bytes());
    }
    out
}

fn decode(bytes: &[u8]) -> Option<(u32, Holders)> {
    let (key_id, rest) = bytes.split_at_checked(4)?;
    let key_id = u32::from_be_bytes(key_id.try_into().ok()?);
    let ids = |bytes: &[u8]| -> BTreeSet<Uuid> { bytes.chunks(16).filter_map(|c| Uuid::from_slice(c).ok()).collect() };
    match rest.len() % 16 {
        0 => Some((key_id, Holders { users: ids(rest), devices: BTreeSet::new() })),
        4 => {
            let (count, rest) = rest.split_at(4);
            let (users, devices) = rest.split_at_checked(16 * u32::from_be_bytes(count.try_into().ok()?) as usize)?;
            Some((key_id, Holders { users: ids(users), devices: ids(devices) }))
        }
        _ => None,
    }
}

impl Inner {
    pub(super) fn forget_generation(&self, group_id: Uuid) {
        self.storage.delete(generation_path(group_id));
    }

    fn generation(&self, group_id: Uuid) -> Option<(u32, Holders)> {
        self.storage.get(generation_path(group_id)).and_then(|b| decode(&b))
    }

    fn set_generation(&self, group_id: Uuid, key_id: u32, holders: &Holders) {
        let record = encode(key_id, holders);
        if self.storage.get(generation_path(group_id)).as_deref() != Some(record.as_slice()) {
            self.storage.put(generation_path(group_id), record);
        }
    }

    /// Who has held the group's latest generation, as far as this device
    /// knows: what goes with that generation when this device wraps it
    /// for another. Nobody, for a generation it keeps no record of.
    pub(super) fn holders_of_latest(&self, group_id: Uuid) -> Vec<Uuid> {
        let latest = self.keyring.latest(group_id).map(|(key_id, _)| key_id);
        match self.generation(group_id) {
            Some((key_id, holders)) if Some(key_id) == latest => holders.users.into_iter().collect(),
            _ => Vec::new(),
        }
    }

    /// The keys a wrap brought, each with the device that wrapped it and
    /// what that device said: kept for the newest of each group, as who
    /// has held it. A generation that took another's place under the same
    /// id starts over: nobody who held the first is held against it.
    pub(super) fn heard_generations(&mut self, events: &[KeyEvent]) {
        let mut newest: BTreeMap<Uuid, (u32, Uuid, &Vec<Uuid>, bool)> = BTreeMap::new();
        for event in events {
            let (group_id, key_id, from, roster, replaced) = match event {
                KeyEvent::Received { group_id, key_id, from, roster } => (group_id, key_id, from, roster, false),
                KeyEvent::Replaced { group_id, key_id, from, roster } => (group_id, key_id, from, roster, true),
                _ => continue,
            };
            if newest.get(group_id).is_none_or(|(held, ..)| held <= key_id) {
                newest.insert(*group_id, (*key_id, *from, roster, replaced));
            }
        }
        for (group_id, (key_id, from, roster, replaced)) in newest {
            let before = self.generation(group_id);
            if before.as_ref().is_some_and(|(known, _)| *known > key_id) || self.keyring.latest(group_id).is_none_or(|(latest, _)| latest != key_id) {
                continue;
            }
            let mut holders = Holders { users: roster.iter().copied().collect(), devices: BTreeSet::from([from, self.device_id]) };
            if let Some((known, held)) = before
                && known == key_id
                && !replaced
            {
                holders.users.extend(held.users);
                holders.devices.extend(held.devices);
            }
            self.set_generation(group_id, key_id, &holders);
        }
    }

    /// One group's turn in a sync, before its log: lists its members
    /// (kept for `known_members`) and the devices that hold its keys, and
    /// mints the next key generation when a user or a device that has
    /// held the latest one is gone. Whether this device minted it. A
    /// server that cannot say who the members are decides nothing, one
    /// that cannot say which devices hold the keys decides nothing about
    /// devices, and the sync goes on. A rotation that is due and could
    /// not be published is an error, and stays due.
    pub(super) async fn rotate_if_due(&mut self, group_id: Uuid) -> Result<bool, CoreError> {
        let Some((latest, _)) = self.keyring.latest(group_id) else { return Ok(false) };
        let members = match self.connect.list_members(group_id).await {
            Ok(members) => members,
            Err(e) if unanswered(&e) || e.code == Code::PermissionDenied => return Ok(false),
            Err(e) => return Err(e.into()),
        };
        self.remember_members(group_id, &members);
        let users: BTreeSet<Uuid> = members.iter().map(|m| m.user_id).collect();
        let devices: Option<BTreeSet<Uuid>> = crate::keys::Devices::list_devices(&self.connect, self.device_id, group_id).await.ok().map(|devices| devices.into_iter().map(|d| d.id).collect());
        // Who has held the latest generation. A record of an earlier one
        // says who held that; they are carried over, since nothing said
        // who the newer one was wrapped for.
        let held = match self.generation(group_id) {
            Some((key_id, holders)) if key_id <= latest => holders,
            _ => Holders::default(),
        };
        let here = Holders { users, devices: devices.clone().unwrap_or_else(|| held.devices.clone()) };
        if held.users.is_subset(&here.users) && held.devices.is_subset(&here.devices) {
            // Everyone and every device that has held this generation is
            // still here; who joined since is here under it too.
            self.set_generation(group_id, latest, &here);
            return Ok(false);
        }
        // The record stays as it is until the rotation is published or
        // adopted: one that fails is due again at the next sync.
        let now = Holders { users: here.users, devices: devices.unwrap_or_default() };
        let events = self.rotate(group_id, &now).await?;
        Ok(events.iter().any(|e| matches!(e, KeyEvent::Published { .. })))
    }

    /// Mints the group's next generation for the members and holders
    /// named, or adopts the one another device published first, and keeps
    /// who holds it.
    pub(super) async fn rotate(&mut self, group_id: Uuid, now: &Holders) -> Result<Vec<KeyEvent>, CoreError> {
        let roster: Vec<Uuid> = now.users.iter().copied().collect();
        let held = self.held();
        let mut kx = KeyExchange { device_id: self.device_id, device_key: &*self.device_key, keyring: &mut self.keyring, pins: &mut self.pins, rng: &mut self.rng };
        let rotated = kx.rotate(&self.connect, group_id, &roster, &held).await;
        self.persist_trust(Some(group_id));
        let events = rotated?;
        self.heard_generations(&events);
        if let Some(KeyEvent::Published { key_id, .. }) = events.iter().find(|e| matches!(e, KeyEvent::Published { .. })) {
            self.set_generation(group_id, *key_id, now);
        }
        Ok(events)
    }
}
