//! What a screen shows that no object holds: the derivations
//! (`docs/01-deappje/07-shells.md`, "The rule that keeps three shells one
//! app"). Each is a pure function over what the device holds, in its own
//! module; here they are `Core`'s methods, so every shell gets the same
//! answer through its bindings and none computes one itself. None of them
//! calls the server.

use uuid::Uuid;

use super::Core;
use crate::timeline::{TimelineEntry, TimelineKind};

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
}
