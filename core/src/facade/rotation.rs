//! The rotation after a member is gone (`docs/01-deappje/02-device.md`,
//! "Key rotation"): once a user is out of a group, one of the devices
//! that still hold its keys mints the next generation and wraps it for
//! the holders that remain, so what is written from then on is not the
//! leaver's to read. The server pushes a `rotate` wake-up to every
//! remaining holder, the shells answer every wake-up with `sync`, and a
//! browser gets none; so the rotation is `sync`'s, and a device finds out
//! that one is due by itself: it keeps, per group, who has been a member
//! while the key generation it holds as the latest was the latest
//! (`w/<group>`), and when one of them is no longer in the member list, it
//! rotates. Two holders that notice at once both mint; the server takes
//! one publisher per key id and the other adopts
//! (`KeyExchange::rotate`). A device removed by its own user changes no
//! membership and brings no rotation here: that is `remove_device`'s
//! answer and `rotate_keys`, a person's call.

use std::collections::BTreeSet;

use uuid::Uuid;

use super::offline::unanswered;
use super::{CoreError, Inner};
use crate::api::Code;
use crate::keys::{KeyEvent, KeyExchange};

fn generation_path(group_id: Uuid) -> String {
    format!("w/{group_id}")
}

/// The record under `w/<group>`: the key generation as four bytes, then
/// sixteen per user.
fn encode(key_id: u32, users: &BTreeSet<Uuid>) -> Vec<u8> {
    let mut out = key_id.to_be_bytes().to_vec();
    for user in users {
        out.extend_from_slice(user.as_bytes());
    }
    out
}

fn decode(bytes: &[u8]) -> Option<(u32, BTreeSet<Uuid>)> {
    let (key_id, users) = bytes.split_at_checked(4)?;
    if users.len() % 16 != 0 {
        return None;
    }
    Some((u32::from_be_bytes(key_id.try_into().ok()?), users.chunks(16).filter_map(|c| Uuid::from_slice(c).ok()).collect()))
}

impl Inner {
    pub(super) fn forget_generation(&self, group_id: Uuid) {
        self.storage.delete(generation_path(group_id));
    }

    /// One group's turn in a sync, before its log: lists its members
    /// (kept for `known_members`), and mints the next key generation when
    /// someone who was a member under the latest one is gone. Whether this
    /// device minted it. A server that cannot say who the members are
    /// decides nothing, and the sync goes on.
    pub(super) async fn rotate_if_due(&mut self, group_id: Uuid) -> Result<bool, CoreError> {
        let Some((latest, _)) = self.keyring.latest(group_id) else { return Ok(false) };
        let members = match self.connect.list_members(group_id).await {
            Ok(members) => members,
            Err(e) if unanswered(&e) || e.code == Code::PermissionDenied => return Ok(false),
            Err(e) => return Err(e.into()),
        };
        self.remember_members(group_id, &members);
        let now: BTreeSet<Uuid> = members.iter().map(|m| m.user_id).collect();
        let before = self.storage.get(generation_path(group_id)).and_then(|b| decode(&b));
        let (minted, generation, users) = match before {
            // Everyone who was here under this generation still is; who
            // joined since is here under it too.
            Some((key_id, users)) if key_id == latest && users.is_subset(&now) => (false, latest, now),
            Some((key_id, _)) if key_id == latest => {
                let mut kx = KeyExchange { device_id: self.device_id, device_key: &*self.device_key, keyring: &mut self.keyring, pins: &mut self.pins, rng: &mut self.rng };
                let events = kx.rotate(&self.connect, group_id).await?;
                self.persist_trust(Some(group_id));
                let minted = events.iter().any(|e| matches!(e, KeyEvent::Published { .. }));
                (minted, self.keyring.latest(group_id).map_or(latest, |(key_id, _)| key_id), now)
            }
            // A generation this device has not kept company with yet
            // (minted elsewhere, by `rotate_keys`, or the first it sees):
            // it begins with who is here now.
            _ => (false, latest, now),
        };
        let record = encode(generation, &users);
        if self.storage.get(generation_path(group_id)).as_deref() != Some(record.as_slice()) {
            self.storage.put(generation_path(group_id), record);
        }
        Ok(minted)
    }
}
