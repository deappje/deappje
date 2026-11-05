//! Poll tallies, derived from a poll and its votes and never stored
//! (`docs/01-deappje/06-object-types.md`). One rule for `choice` and
//! `dates`:
//!
//! - A voter is a user with a vote under the poll (one per user, by its
//!   derived id). An answer on an option the poll no longer has is
//!   ignored; an option a vote does not answer counts as `no` for that
//!   voter, so `yes + maybe + no` is the number of voters on every option.
//! - A poll that is not `multi` takes one `yes` per vote: the first in the
//!   poll's option order; a further `yes` of the same vote counts as `no`.
//!   `maybe` is the datepicker's "if need be" and is counted as given on
//!   either kind.
//! - Options come in `pos` order (then by id). `leading` is every option
//!   with the most `yes` and, among those, the most `maybe`; empty while
//!   no option has a `yes` or a `maybe`.
//! - `closed` is `closes_at` having passed on the device's clock; votes
//!   are counted as they stand either way.

use std::collections::BTreeMap;

use uuid::Uuid;

use crate::facade::{ObjectBody, ObjectView};
use crate::types::{AnswerKind, PollKind};

/// The answers on one option.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct OptionTally {
    /// The option.
    pub option_id: Uuid,
    /// Its text, for a choice.
    pub text: String,
    /// Its slot, milliseconds since the epoch, for dates.
    pub slot: Option<i64>,
    /// How many said yes.
    pub yes: u32,
    /// How many said maybe.
    pub maybe: u32,
    /// How many voters said no or did not answer it.
    pub no: u32,
    /// Who said yes, by user id.
    pub yes_voters: Vec<Uuid>,
    /// Who said maybe, by user id.
    pub maybe_voters: Vec<Uuid>,
    /// The signed-in user's answer on it; none when they have not voted.
    pub mine: Option<AnswerKind>,
}

/// A poll's tally.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct PollTally {
    /// The poll.
    pub poll_id: Uuid,
    /// A choice or dates.
    pub kind: PollKind,
    /// Whether several answers may be yes.
    pub multi: bool,
    /// How many users voted.
    pub voters: u32,
    /// Whether the signed-in user voted.
    pub voted: bool,
    /// Whether it has closed.
    pub closed: bool,
    /// The options in order, each with its answers.
    pub options: Vec<OptionTally>,
    /// The options in the lead, in order (see the module).
    pub leading: Vec<Uuid>,
}

/// The tally of a poll among the group's objects, for the signed-in user
/// `me` at `now_ms`; none when `poll_id` is not a poll among them.
pub fn tally(objects: &[ObjectView], poll_id: Uuid, me: Option<Uuid>, now_ms: i64) -> Option<PollTally> {
    let poll = objects.iter().find(|o| o.id == poll_id)?;
    let ObjectBody::Poll(body) = &poll.body else { return None };
    let mut options: Vec<&crate::types::PollOption> = body.options.iter().collect();
    options.sort_by(|a, b| a.pos.total_cmp(&b.pos).then_with(|| a.id.cmp(&b.id)));
    // One vote per user: its derived id makes it so, and a second object by
    // the same author (a writer that is not this core) loses to the lower id.
    let mut votes: BTreeMap<Uuid, &crate::types::Vote> = BTreeMap::new();
    let mut by_id: Vec<&ObjectView> = objects.iter().filter(|o| o.parent_id == Some(poll_id)).collect();
    by_id.sort_by_key(|o| o.id);
    for o in by_id {
        if let ObjectBody::Vote(v) = &o.body {
            votes.entry(o.author).or_insert(v);
        }
    }
    let mut tallies: Vec<OptionTally> = options.iter().map(|o| OptionTally { option_id: o.id, text: o.text.clone(), slot: o.slot, yes: 0, maybe: 0, no: 0, yes_voters: Vec::new(), maybe_voters: Vec::new(), mine: None }).collect();
    for (user, vote) in &votes {
        let mut said_yes = false;
        for t in &mut tallies {
            let given = vote.answers.iter().find(|a| a.option_id == t.option_id).map_or(AnswerKind::No, |a| a.answer);
            let counted = if given == AnswerKind::Yes && !body.multi && said_yes { AnswerKind::No } else { given };
            match counted {
                AnswerKind::Yes => {
                    said_yes = true;
                    t.yes += 1;
                    t.yes_voters.push(*user);
                }
                AnswerKind::Maybe => {
                    t.maybe += 1;
                    t.maybe_voters.push(*user);
                }
                AnswerKind::No => t.no += 1,
            }
            if Some(*user) == me {
                t.mine = Some(counted);
            }
        }
    }
    let best = tallies.iter().map(|t| (t.yes, t.maybe)).max().filter(|best| *best != (0, 0));
    let leading = tallies.iter().filter(|t| Some((t.yes, t.maybe)) == best).map(|t| t.option_id).collect();
    Some(PollTally {
        poll_id,
        kind: body.kind,
        multi: body.multi,
        voters: votes.len() as u32,
        voted: me.is_some_and(|me| votes.contains_key(&me)),
        closed: body.closes_at.is_some_and(|at| now_ms >= at),
        options: tallies,
        leading,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids;
    use crate::types::{Answer, Poll, PollOption, Vote};

    fn user(n: u128) -> Uuid {
        Uuid::from_u128(n)
    }

    fn option(id: u128, text: &str, slot: Option<i64>, pos: f64) -> PollOption {
        PollOption { id: user(id), text: text.into(), slot, pos }
    }

    fn poll(id: u128, kind: PollKind, multi: bool, closes_at: Option<i64>, options: Vec<PollOption>) -> ObjectView {
        ObjectView { id: user(id), parent_id: None, author: user(1), authored_at_ms: 0, edited_at_ms: 0, seq: 1, pending: false, body: ObjectBody::Poll(Poll { question: "?".into(), kind, options, multi, closes_at }) }
    }

    fn vote(poll: u128, by: u128, answers: &[(u128, AnswerKind)]) -> ObjectView {
        let body = Vote { answers: answers.iter().map(|(o, a)| Answer { option_id: user(*o), answer: *a }).collect() };
        ObjectView { id: ids::vote(user(poll), user(by)), parent_id: Some(user(poll)), author: user(by), authored_at_ms: 0, edited_at_ms: 0, seq: 1, pending: false, body: ObjectBody::Vote(body) }
    }

    fn counts(t: &PollTally) -> Vec<(u32, u32, u32)> {
        t.options.iter().map(|o| (o.yes, o.maybe, o.no)).collect()
    }

    use AnswerKind::{Maybe, No, Yes};

    #[test]
    fn a_choice_poll_counts_one_yes_per_vote_in_option_order() {
        // Options out of order in the value: pos decides.
        let objects = vec![
            poll(60, PollKind::Choice, false, None, vec![option(3, "c", None, 3.0), option(1, "a", None, 1.0), option(2, "b", None, 2.0)]),
            vote(60, 1, &[(1, Yes)]),
            vote(60, 2, &[(2, Yes)]),
            vote(60, 3, &[(2, Yes), (3, Yes)]),
            vote(60, 4, &[(9, Yes)]),
            vote(61, 5, &[(1, Yes)]),
        ];
        let t = tally(&objects, user(60), Some(user(3)), 0).unwrap();
        assert_eq!(t.options.iter().map(|o| o.text.as_str()).collect::<Vec<_>>(), vec!["a", "b", "c"]);
        assert_eq!((t.voters, t.voted, t.closed, t.kind, t.multi), (4, true, false, PollKind::Choice, false));
        assert_eq!(counts(&t), vec![(1, 0, 3), (2, 0, 2), (0, 0, 4)], "a second yes of one vote is no; an answer on a gone option is nothing");
        assert_eq!(t.options[1].yes_voters, vec![user(2), user(3)]);
        assert_eq!(t.options.iter().map(|o| o.mine).collect::<Vec<_>>(), vec![Some(No), Some(Yes), Some(No)]);
        assert_eq!(t.leading, vec![user(2)]);
        // Someone who has not voted has no answer of their own.
        let t = tally(&objects, user(60), Some(user(8)), 0).unwrap();
        assert!(!t.voted && t.options.iter().all(|o| o.mine.is_none()));
        assert_eq!(tally(&objects, user(61), None, 0), None, "no such poll");
        assert_eq!(tally(&objects, ids::vote(user(60), user(1)), None, 0), None, "a vote is not a poll");
    }

    #[test]
    fn a_multi_choice_poll_counts_every_yes() {
        let objects = vec![poll(60, PollKind::Choice, true, None, vec![option(1, "a", None, 1.0), option(2, "b", None, 2.0)]), vote(60, 1, &[(1, Yes), (2, Yes)]), vote(60, 2, &[(1, Yes)])];
        let t = tally(&objects, user(60), None, 0).unwrap();
        assert_eq!(counts(&t), vec![(2, 0, 0), (1, 0, 1)]);
        assert_eq!(t.leading, vec![user(1)]);
    }

    #[test]
    fn a_dates_poll_counts_yes_maybe_and_no_and_leads_by_yes_then_maybe() {
        let objects = vec![
            poll(60, PollKind::Dates, true, Some(1_000), vec![option(1, "", Some(100), 1.0), option(2, "", Some(200), 2.0), option(3, "", Some(300), 3.0)]),
            vote(60, 1, &[(1, Yes), (2, Yes), (3, No)]),
            vote(60, 2, &[(1, Yes), (2, Yes), (3, Maybe)]),
            vote(60, 3, &[(1, Maybe), (2, No)]),
        ];
        let t = tally(&objects, user(60), Some(user(3)), 999).unwrap();
        assert_eq!(counts(&t), vec![(2, 1, 0), (2, 0, 1), (0, 1, 2)]);
        assert_eq!(t.options.iter().map(|o| o.slot).collect::<Vec<_>>(), vec![Some(100), Some(200), Some(300)]);
        assert_eq!(t.options[0].maybe_voters, vec![user(3)]);
        assert_eq!(t.options.iter().map(|o| o.mine).collect::<Vec<_>>(), vec![Some(Maybe), Some(No), Some(No)]);
        assert_eq!(t.leading, vec![user(1)], "two yes each, the maybe decides");
        assert!(!t.closed);
        assert!(tally(&objects, user(60), None, 1_000).unwrap().closed);
    }

    #[test]
    fn nobody_leads_an_empty_poll_and_a_tie_names_every_leader() {
        let options = vec![option(1, "a", None, 1.0), option(2, "b", None, 1.0), option(3, "c", None, 2.0)];
        let mut objects = vec![poll(60, PollKind::Choice, false, None, options)];
        let t = tally(&objects, user(60), None, 0).unwrap();
        assert_eq!((t.voters, t.leading.len()), (0, 0));
        assert_eq!(t.options.iter().map(|o| o.option_id).collect::<Vec<_>>(), vec![user(1), user(2), user(3)], "equal pos: by id");
        objects.push(vote(60, 1, &[(1, Yes)]));
        objects.push(vote(60, 2, &[(3, Yes)]));
        objects.push(vote(60, 3, &[(2, No)]));
        let t = tally(&objects, user(60), None, 0).unwrap();
        assert_eq!(t.leading, vec![user(1), user(3)]);
        assert_eq!(counts(&t), vec![(1, 0, 2), (0, 0, 3), (1, 0, 2)]);
    }
}
