//! What the device last heard from the server, kept for when the server
//! cannot be reached (`docs/01-deappje/07-shells.md`: the app is offline
//! first). A group's rows are the device's own and need no server; who is
//! in a group and what the caller may do in it are the server's to say,
//! so the core keeps its last word on each beside the store: `r/<group>`
//! (the caller's role, for every group of the last list) and `m/<group>`
//! (the members as last listed). The calls here ask the server first and
//! fall back on those, and every answer says which it is (`fresh`).

use std::collections::BTreeMap;

use uuid::Uuid;

use super::{Core, CoreError, GroupView, Inner};
use crate::api::{ApiError, Code};
use crate::connect::Membership;
use crate::proto;
use crate::schema::Message as _;
use crate::shell::Storage;
use crate::store::Phase;

/// The groups the user is in, as far as the device knows.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct KnownGroups {
    /// The groups, as `list_groups` answers them.
    pub groups: Vec<GroupView>,
    /// Whether the server said so just now; otherwise this is what it
    /// said last, and the server could not be reached.
    pub fresh: bool,
}

/// A group's members, as far as the device knows.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct KnownMembers {
    /// The members, as `list_members` answers them.
    pub members: Vec<Membership>,
    /// Whether the server said so just now; otherwise this is what it
    /// said last, and the server could not be reached.
    pub fresh: bool,
}

fn role_path(group_id: Uuid) -> String {
    format!("r/{group_id}")
}

fn members_path(group_id: Uuid) -> String {
    format!("m/{group_id}")
}

/// A role as it is kept: its name, or `-` where the server named none (an
/// older server), so the record is never empty.
const NO_ROLE: &str = "-";

/// Whether a call failed without the server answering the question: it
/// could not be reached, or it failed. A refusal (not signed in, not a
/// member, not found) is an answer, and what the device remembers must
/// not stand in for it.
pub(super) fn unanswered(e: &ApiError) -> bool {
    matches!(e.code, Code::Unavailable | Code::Internal)
}

impl Inner {
    pub(super) fn load_roles(storage: &dyn Storage) -> BTreeMap<Uuid, String> {
        let mut roles = BTreeMap::new();
        for key in storage.keys("r/".to_owned()) {
            let Some(group_id) = key.strip_prefix("r/").and_then(|s| s.parse::<Uuid>().ok()) else { continue };
            if let Some(role) = storage.get(key.clone()).and_then(|b| String::from_utf8(b).ok()) {
                roles.insert(group_id, if role == NO_ROLE { String::new() } else { role });
            }
        }
        roles
    }

    /// Keeps the caller's role in a group, as the server said it.
    pub(super) fn set_role(&mut self, group_id: Uuid, role: &str) {
        if self.roles.insert(group_id, role.to_owned()).as_deref() != Some(role) {
            self.storage.put(role_path(group_id), if role.is_empty() { NO_ROLE } else { role }.as_bytes().to_vec());
        }
    }

    /// Forgets the caller's role in a group and its members: the group is
    /// not the user's any more, or the device drops it.
    pub(super) fn forget_heard(&mut self, group_id: Uuid) {
        if self.roles.remove(&group_id).is_some() {
            self.storage.delete(role_path(group_id));
        }
        self.storage.delete(members_path(group_id));
    }

    /// A group as a screen lists it, with where this device stands in it.
    pub(super) fn group_view(&self, id: Uuid, parent_group_id: Option<Uuid>, role: String) -> GroupView {
        GroupView {
            id,
            parent_group_id,
            role,
            holds_keys: self.keyring.holds(id),
            phase: match self.store.group(id).map(|s| &s.phase) {
                Some(Phase::Holder) => "holder",
                Some(Phase::CatchingUp { .. }) => "catching_up",
                _ => "new",
            }
            .to_owned(),
        }
    }

    /// Keeps a group's members as the server just listed them.
    pub(super) fn remember_members(&self, group_id: Uuid, members: &[Membership]) {
        let record = proto::ListMembersResponse {
            members: members.iter().map(|m| proto::Membership { id: m.id.to_string(), group_id: m.group_id.to_string(), user_id: m.user_id.to_string(), role: m.role.clone(), joined_at_ms: m.joined_at_ms }).collect(),
        }
        .encode();
        if self.storage.get(members_path(group_id)).as_deref() != Some(record.as_slice()) {
            self.storage.put(members_path(group_id), record);
        }
    }

    /// A group's members as the server last listed them, if it ever did.
    pub(super) fn remembered_members(&self, group_id: Uuid) -> Option<Vec<Membership>> {
        let record = proto::ListMembersResponse::decode(&self.storage.get(members_path(group_id))?).ok()?;
        record
            .members
            .into_iter()
            .map(|m| Some(Membership { id: m.id.parse().ok()?, group_id: m.group_id.parse().ok()?, user_id: m.user_id.parse().ok()?, role: m.role, joined_at_ms: m.joined_at_ms }))
            .collect()
    }
}

#[cfg_attr(not(target_arch = "wasm32"), uniffi::export)]
impl Core {
    /// The groups the user is in, from the server when it answers and
    /// otherwise as it last listed them, with `fresh` saying which: what a
    /// groups screen and a group's screen read, so the caller's role (a
    /// viewer is offered no write) is there without a network. Each group
    /// carries where this device stands in it now, fresh or not. An empty
    /// list that is not fresh is a device that never heard one. A refusal
    /// (the session ended) is an error, as from `list_groups`.
    pub async fn known_groups(&self) -> Result<KnownGroups, CoreError> {
        let mut inner = self.inner.lock().await;
        match inner.connect.list_groups().await {
            Ok(groups) => {
                inner.remember_roles(&groups);
                Ok(KnownGroups { groups: groups.into_iter().map(|g| inner.group_view(g.id, g.parent_group_id, g.role)).collect(), fresh: true })
            }
            Err(e) if unanswered(&e) => {
                let groups = inner.roles.iter().map(|(id, role)| inner.group_view(*id, inner.parents.get(id).copied(), role.clone())).collect();
                Ok(KnownGroups { groups, fresh: false })
            }
            Err(e) => Err(e.into()),
        }
    }

    /// A group's members, from the server when it answers and otherwise
    /// as it last listed them (`list_members` and `known_members` keep
    /// that list), with `fresh` saying which. Their
    /// names are the group's `member_profile` objects, which the device
    /// holds. When the server cannot be reached and never listed this
    /// group to this device, the failure stands; so does a refusal (the
    /// caller is no member any more).
    pub async fn known_members(&self, group_id: Uuid) -> Result<KnownMembers, CoreError> {
        let inner = self.inner.lock().await;
        match inner.connect.list_members(group_id).await {
            Ok(members) => {
                inner.remember_members(group_id, &members);
                Ok(KnownMembers { members, fresh: true })
            }
            Err(e) if unanswered(&e) => match inner.remembered_members(group_id) {
                Some(members) => Ok(KnownMembers { members, fresh: false }),
                None => Err(e.into()),
            },
            Err(e) => Err(e.into()),
        }
    }
}
