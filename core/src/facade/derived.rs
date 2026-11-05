//! What a screen shows that no object holds: the derivations
//! (`docs/01-deappje/07-shells.md`, "The rule that keeps three shells one
//! app"). Each is a pure function over what the device holds, in its own
//! module; here they are `Core`'s methods, so every shell gets the same
//! answer through its bindings and none computes one itself. None of them
//! calls the server.

use uuid::Uuid;

use super::{Core, CoreError};
use crate::calendar::CalendarEntry;
use crate::civil::{DAY_MS, Date};
use crate::money::{ExpenseShare, PoolBalances};
use crate::polls::PollTally;
use crate::timeline::{TimelineEntry, TimelineKind};

fn invalid(reason: &str) -> CoreError {
    CoreError::Invalid { reason: reason.to_owned() }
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
}
