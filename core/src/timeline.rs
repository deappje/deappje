//! The timeline: a projection of what the device holds, never stored
//! (`docs/01-deappje/06-object-types.md`, "The timeline is the log,
//! rendered"). Every device that holds the same rows computes the same
//! entries, which is why the projection reads the rows as they are now and
//! keeps no memory of what it saw before:
//!
//! 1. **Classify.** A live object is an event at its `authored_at` by its
//!    author; its type and its parent's type name the kind (a photo under
//!    an album is `photo_added`, a message under a message `thread_reply`).
//!    Three kinds are read off the value as it stands, at its `edited_at`:
//!    a todo item that is done and was edited since it was made is
//!    `todo_ticked` (by nobody: a value names its author, not its last
//!    editor), a vote is `voted` and a reaction `reacted` at their last
//!    change. Any other edit shows on the object, not here, and a
//!    tombstone carries nothing to describe.
//! 2. **Collapse.** Events of one group, one actor, one kind and one
//!    parent, in time order, fold into one entry as long as each is less
//!    than an hour after the entry's first; the next one starts a new
//!    entry. A post is never folded.
//! 3. **Interleave.** A post is an entry at its `authored_at`, carrying
//!    its photos, comments and reactions; entries sort by their newest
//!    event, newest first.
//! 4. **Filter** by kind is the caller's; a subgroup's entries come with
//!    its parent's for a device that holds both.

use std::collections::BTreeMap;

use uuid::Uuid;

use crate::civil::HOUR_MS;
use crate::facade::{ObjectBody, ObjectView};
use crate::ids;

/// What an entry of the timeline is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Enum))]
#[serde(rename_all = "snake_case")]
pub enum TimelineKind {
    /// A post, with its photos, comments and reactions.
    Post,
    /// Photos added to an album (the subject).
    PhotoAdded,
    /// An album made.
    AlbumCreated,
    /// A comment on anything but a post (the subject).
    Commented,
    /// A reaction on anything but a post (the subject).
    Reacted,
    /// A todo list made.
    ListCreated,
    /// Items added to a todo list (the subject).
    TodoAdded,
    /// Items of a todo list (the subject) ticked off; the actor is unknown.
    TodoTicked,
    /// A note made.
    NoteCreated,
    /// A note (the subject) edited: one editing session each.
    NoteEdited,
    /// An expense pool made (never the general pool, which makes itself).
    PoolCreated,
    /// Expenses added to a pool (the subject).
    ExpenseAdded,
    /// Settlements recorded in a pool (the subject).
    Settled,
    /// A calendar event made.
    EventCreated,
    /// A poll started.
    PollStarted,
    /// A vote on a poll (the subject), at its last change.
    Voted,
    /// Chat messages sent.
    MessageSent,
    /// Replies in a thread (the subject is the thread's first message).
    ThreadReply,
    /// A venue recommended.
    VenueAdded,
}

/// How many reacted with one emoji.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct ReactionCount {
    /// The emoji.
    pub emoji: String,
    /// How many users reacted with it.
    pub count: u32,
    /// Whether the signed-in user is one of them.
    pub mine: bool,
}

/// One entry of the timeline: a post, or activity folded into one line.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct TimelineEntry {
    /// Where it happened: the group asked for, or a subgroup of it.
    pub group_id: Uuid,
    /// What it is.
    pub kind: TimelineKind,
    /// Who did it; none where the value cannot say (`todo_ticked`).
    pub actor: Option<Uuid>,
    /// When: the newest event folded in. Entries sort by it, newest first.
    pub at_ms: i64,
    /// The oldest event folded in.
    pub first_at_ms: i64,
    /// How many events were folded in: "added 12 photos".
    pub count: u32,
    /// The objects of those events, newest first; a post's own id.
    pub object_ids: Vec<Uuid>,
    /// The parent the events share: the album, the list, the note, the
    /// pool, the poll, the thread, what was commented on.
    pub subject_id: Option<Uuid>,
    /// The subject's type as `ObjectBody` names it (`Album`); empty
    /// without a subject or when the device does not hold it.
    pub subject_type: String,
    /// The subject's title: an album's or a list's title, a poll's
    /// question, the start of a message.
    pub subject_title: String,
    /// A post only: whether it was edited after it was made.
    pub edited: bool,
    /// A post only: its photos, oldest first.
    pub photo_ids: Vec<Uuid>,
    /// A post only: its comments, oldest first.
    pub comment_ids: Vec<Uuid>,
    /// A post only: its reactions per emoji, the most used first.
    pub reactions: Vec<ReactionCount>,
}

/// The most of a text that a title carries.
const TITLE_CHARS: usize = 80;

fn excerpt(text: &str) -> String {
    let line = text.lines().find(|l| !l.trim().is_empty()).unwrap_or("").trim();
    if line.chars().count() <= TITLE_CHARS { line.to_owned() } else { line.chars().take(TITLE_CHARS - 1).chain(std::iter::once('…')).collect() }
}

/// What to call an object in one line: its title, its name, its question,
/// or the start of its text.
pub fn title_of(body: &ObjectBody) -> String {
    match body {
        ObjectBody::GroupProfile(b) => excerpt(&b.name),
        ObjectBody::MemberProfile(b) => excerpt(&b.display_name),
        ObjectBody::InviteSecret(_) | ObjectBody::NoteUpdate(_) | ObjectBody::Vote(_) | ObjectBody::Settlement(_) => String::new(),
        ObjectBody::Post(b) => excerpt(&b.text),
        ObjectBody::Photo(b) => excerpt(&b.caption),
        ObjectBody::Album(b) => excerpt(&b.title),
        ObjectBody::Comment(b) => excerpt(&b.text),
        ObjectBody::Reaction(b) => excerpt(&b.emoji),
        ObjectBody::TodoList(b) => excerpt(&b.title),
        ObjectBody::TodoItem(b) => excerpt(&b.text),
        ObjectBody::Note(b) => excerpt(&b.title),
        ObjectBody::Expense(b) => excerpt(&b.description),
        ObjectBody::TicketShare(b) => excerpt(&b.holder_name),
        ObjectBody::ExpensePool(b) => excerpt(&b.title),
        ObjectBody::Event(b) => excerpt(&b.title),
        ObjectBody::Poll(b) => excerpt(&b.question),
        ObjectBody::Message(b) => excerpt(&b.text),
        ObjectBody::Venue(b) => excerpt(&b.name),
    }
}

/// The type's name as `ObjectBody` carries it across the bindings.
pub fn type_tag(body: &ObjectBody) -> String {
    format!("{:?}", body.object_type())
}

/// The reactions among `objects` on one target, per emoji: the most used
/// first, then by emoji.
pub fn reactions_on(objects: &[ObjectView], target: Uuid, me: Option<Uuid>) -> Vec<ReactionCount> {
    let mut by_emoji: BTreeMap<&str, (u32, bool)> = BTreeMap::new();
    for o in objects.iter().filter(|o| o.parent_id == Some(target)) {
        if let ObjectBody::Reaction(r) = &o.body {
            let slot = by_emoji.entry(r.emoji.as_str()).or_default();
            slot.0 += 1;
            slot.1 |= Some(o.author) == me;
        }
    }
    let mut out: Vec<ReactionCount> = by_emoji.into_iter().map(|(emoji, (count, mine))| ReactionCount { emoji: emoji.to_owned(), count, mine }).collect();
    out.sort_by(|a, b| b.count.cmp(&a.count).then_with(|| a.emoji.cmp(&b.emoji)));
    out
}

/// One classified event, before the collapse.
struct Occurrence {
    kind: TimelineKind,
    actor: Option<Uuid>,
    at_ms: i64,
    object_id: Uuid,
    subject_id: Option<Uuid>,
}

/// Step 1: the events an object stands for.
fn classify(group_id: Uuid, o: &ObjectView, by_id: &BTreeMap<Uuid, &ObjectView>, out: &mut Vec<Occurrence>) {
    let parent = o.parent_id.and_then(|p| by_id.get(&p).copied());
    let under_post = parent.is_some_and(|p| matches!(p.body, ObjectBody::Post(_)));
    let made = |kind, subject_id| Occurrence { kind, actor: Some(o.author), at_ms: o.authored_at_ms, object_id: o.id, subject_id };
    match &o.body {
        ObjectBody::Photo(_) => {
            if parent.is_some_and(|p| matches!(p.body, ObjectBody::Album(_))) {
                out.push(made(TimelineKind::PhotoAdded, o.parent_id));
            }
        }
        ObjectBody::Album(_) => out.push(made(TimelineKind::AlbumCreated, None)),
        ObjectBody::Comment(_) if !under_post => out.push(made(TimelineKind::Commented, o.parent_id)),
        ObjectBody::Reaction(_) if !under_post => out.push(Occurrence { at_ms: o.edited_at_ms, ..made(TimelineKind::Reacted, o.parent_id) }),
        ObjectBody::TodoList(_) => out.push(made(TimelineKind::ListCreated, None)),
        ObjectBody::TodoItem(item) => {
            out.push(made(TimelineKind::TodoAdded, o.parent_id));
            if item.done && o.edited_at_ms > o.authored_at_ms {
                out.push(Occurrence { kind: TimelineKind::TodoTicked, actor: None, at_ms: o.edited_at_ms, object_id: o.id, subject_id: o.parent_id });
            }
        }
        ObjectBody::Note(_) => out.push(made(TimelineKind::NoteCreated, None)),
        ObjectBody::NoteUpdate(_) => out.push(made(TimelineKind::NoteEdited, o.parent_id)),
        ObjectBody::ExpensePool(_) if o.id != ids::general_pool(group_id) => out.push(made(TimelineKind::PoolCreated, None)),
        ObjectBody::Expense(_) => out.push(made(TimelineKind::ExpenseAdded, o.parent_id)),
        ObjectBody::Settlement(_) => out.push(made(TimelineKind::Settled, o.parent_id)),
        ObjectBody::Event(_) => out.push(made(TimelineKind::EventCreated, None)),
        ObjectBody::Poll(_) => out.push(made(TimelineKind::PollStarted, None)),
        ObjectBody::Vote(_) => out.push(Occurrence { at_ms: o.edited_at_ms, ..made(TimelineKind::Voted, o.parent_id) }),
        ObjectBody::Message(_) => out.push(match o.parent_id {
            Some(thread) => made(TimelineKind::ThreadReply, Some(thread)),
            None => made(TimelineKind::MessageSent, None),
        }),
        ObjectBody::Venue(_) => out.push(made(TimelineKind::VenueAdded, None)),
        // A post is an entry of its own; a profile, an invite's secret, a
        // ticket share, the general pool and what hangs under a post are
        // not activity.
        _ => {}
    }
}

fn post_entry(group_id: Uuid, post: &ObjectView, objects: &[ObjectView], me: Option<Uuid>) -> TimelineEntry {
    let mut children: Vec<&ObjectView> = objects.iter().filter(|o| o.parent_id == Some(post.id)).collect();
    children.sort_by_key(|o| (o.authored_at_ms, o.id));
    TimelineEntry {
        group_id,
        kind: TimelineKind::Post,
        actor: Some(post.author),
        at_ms: post.authored_at_ms,
        first_at_ms: post.authored_at_ms,
        count: 1,
        object_ids: vec![post.id],
        subject_id: None,
        subject_type: String::new(),
        subject_title: String::new(),
        edited: post.edited_at_ms > post.authored_at_ms,
        photo_ids: children.iter().filter(|o| matches!(o.body, ObjectBody::Photo(_))).map(|o| o.id).collect(),
        comment_ids: children.iter().filter(|o| matches!(o.body, ObjectBody::Comment(_))).map(|o| o.id).collect(),
        reactions: reactions_on(objects, post.id, me),
    }
}

/// The timeline of one group's objects, newest first, before any filter
/// or paging.
pub fn project_group(group_id: Uuid, objects: &[ObjectView], me: Option<Uuid>) -> Vec<TimelineEntry> {
    let by_id: BTreeMap<Uuid, &ObjectView> = objects.iter().map(|o| (o.id, o)).collect();
    let mut entries: Vec<TimelineEntry> = objects.iter().filter(|o| matches!(o.body, ObjectBody::Post(_))).map(|post| post_entry(group_id, post, objects, me)).collect();

    let mut occurrences = Vec::new();
    for o in objects {
        classify(group_id, o, &by_id, &mut occurrences);
    }
    // Step 2: one run per actor, kind and parent, oldest first; an entry
    // takes what falls less than an hour after its first event.
    let mut runs: BTreeMap<(TimelineKind, Option<Uuid>, Option<Uuid>), Vec<Occurrence>> = BTreeMap::new();
    for occurrence in occurrences {
        runs.entry((occurrence.kind, occurrence.actor, occurrence.subject_id)).or_default().push(occurrence);
    }
    for ((kind, actor, subject_id), mut run) in runs {
        run.sort_by_key(|e| (e.at_ms, e.object_id));
        let subject = subject_id.and_then(|s| by_id.get(&s).copied());
        let mut folded: Vec<Vec<&Occurrence>> = Vec::new();
        for occurrence in &run {
            match folded.last_mut() {
                Some(entry) if occurrence.at_ms - entry[0].at_ms < HOUR_MS => entry.push(occurrence),
                _ => folded.push(vec![occurrence]),
            }
        }
        for entry in folded {
            entries.push(TimelineEntry {
                group_id,
                kind,
                actor,
                at_ms: entry[entry.len() - 1].at_ms,
                first_at_ms: entry[0].at_ms,
                count: entry.len() as u32,
                object_ids: entry.iter().rev().map(|e| e.object_id).collect(),
                subject_id,
                subject_type: subject.map(|s| type_tag(&s.body)).unwrap_or_default(),
                subject_title: subject.map(|s| title_of(&s.body)).unwrap_or_default(),
                edited: false,
                photo_ids: Vec::new(),
                comment_ids: Vec::new(),
                reactions: Vec::new(),
            });
        }
    }
    sort(&mut entries);
    entries
}

/// Step 3's order: the newest event first; at one instant by kind, then
/// by the entry's newest object, so every device lists them alike.
fn sort(entries: &mut [TimelineEntry]) {
    entries.sort_by(|a, b| b.at_ms.cmp(&a.at_ms).then_with(|| a.kind.cmp(&b.kind)).then_with(|| a.object_ids.first().cmp(&b.object_ids.first())).then_with(|| a.group_id.cmp(&b.group_id)));
}

/// The timeline of a group and the subgroups the device holds, each with
/// its objects: one list, newest first, of the kinds asked for (none
/// named is every kind), from `offset` on, at most `limit` entries (0 is
/// no limit).
pub fn project(groups: &[(Uuid, Vec<ObjectView>)], me: Option<Uuid>, kinds: &[TimelineKind], offset: u32, limit: u32) -> Vec<TimelineEntry> {
    let mut entries: Vec<TimelineEntry> = groups.iter().flat_map(|(group_id, objects)| project_group(*group_id, objects, me)).filter(|e| kinds.is_empty() || kinds.contains(&e.kind)).collect();
    sort(&mut entries);
    let limit = if limit == 0 { usize::MAX } else { limit as usize };
    entries.into_iter().skip(offset as usize).take(limit).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::*;

    const G: Uuid = Uuid::from_u128(0x6000);
    const ANNA: Uuid = Uuid::from_u128(0xA);
    const BOB: Uuid = Uuid::from_u128(0xB);
    const MIN: i64 = 60_000;

    fn obj(id: u128, parent: Option<u128>, author: Uuid, at_ms: i64, body: ObjectBody) -> ObjectView {
        ObjectView { id: Uuid::from_u128(id), parent_id: parent.map(Uuid::from_u128), author, authored_at_ms: at_ms, edited_at_ms: at_ms, seq: id as i64, pending: false, body }
    }

    fn photo() -> ObjectBody {
        ObjectBody::Photo(Photo { width: 1, height: 1, ..Default::default() })
    }

    fn ids_of(entry: &TimelineEntry) -> Vec<u128> {
        entry.object_ids.iter().map(|i| i.as_u128()).collect()
    }

    #[test]
    fn photos_fold_per_author_album_and_hour_anchored_at_the_first() {
        let mut objects = vec![obj(1, None, ANNA, 0, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None })), obj(2, None, ANNA, 0, ObjectBody::Album(Album { title: "Winter".into(), cover_photo_id: None }))];
        // Anna: twelve photos into Summer over 55 minutes, one more at 61
        // minutes after the first, two into Winter; Bob: one into Summer.
        for i in 0..12 {
            objects.push(obj(100 + i, Some(1), ANNA, 10 * MIN + i as i64 * 5 * MIN, photo()));
        }
        objects.push(obj(120, Some(1), ANNA, 71 * MIN, photo()));
        objects.push(obj(130, Some(2), ANNA, 20 * MIN, photo()));
        objects.push(obj(131, Some(2), ANNA, 21 * MIN, photo()));
        objects.push(obj(140, Some(1), BOB, 30 * MIN, photo()));
        let entries: Vec<TimelineEntry> = project_group(G, &objects, None).into_iter().filter(|e| e.kind == TimelineKind::PhotoAdded).collect();
        assert_eq!(entries.len(), 4, "{entries:#?}");
        // Newest first: the late one, the twelve (newest at 65 min), Bob's, Winter's.
        assert_eq!((entries[0].count, entries[0].at_ms, ids_of(&entries[0])), (1, 71 * MIN, vec![120]));
        assert_eq!((entries[1].count, entries[1].first_at_ms, entries[1].at_ms), (12, 10 * MIN, 65 * MIN));
        assert_eq!(ids_of(&entries[1]), (100..112).rev().collect::<Vec<u128>>(), "newest first");
        assert_eq!((entries[1].actor, entries[1].subject_id, entries[1].subject_type.as_str(), entries[1].subject_title.as_str()), (Some(ANNA), Some(Uuid::from_u128(1)), "Album", "Summer"));
        assert_eq!((entries[2].actor, entries[2].count), (Some(BOB), 1));
        assert_eq!((entries[3].subject_title.as_str(), entries[3].count), ("Winter", 2));
    }

    #[test]
    fn exactly_an_hour_after_the_first_starts_a_new_entry() {
        let objects = vec![
            obj(1, None, ANNA, 0, ObjectBody::Message(Message { text: "a".into(), reply_to: None })),
            obj(2, None, ANNA, HOUR_MS - 1, ObjectBody::Message(Message { text: "b".into(), reply_to: None })),
            obj(3, None, ANNA, HOUR_MS, ObjectBody::Message(Message { text: "c".into(), reply_to: None })),
            obj(4, None, ANNA, HOUR_MS + 30 * MIN, ObjectBody::Message(Message { text: "d".into(), reply_to: None })),
        ];
        let entries = project_group(G, &objects, None);
        assert_eq!(entries.iter().map(|e| (e.kind, ids_of(e))).collect::<Vec<_>>(), vec![(TimelineKind::MessageSent, vec![4, 3]), (TimelineKind::MessageSent, vec![2, 1])]);
    }

    #[test]
    fn every_kind_is_named_by_type_and_parent() {
        let pool = ids::general_pool(G).as_u128();
        let mut ticked = obj(21, Some(20), ANNA, 5, ObjectBody::TodoItem(TodoItem { text: "milk".into(), done: true, ..Default::default() }));
        ticked.edited_at_ms = 3 * HOUR_MS;
        let mut vote = obj(61, Some(60), BOB, 6, ObjectBody::Vote(Vote::default()));
        vote.edited_at_ms = 2 * HOUR_MS;
        let objects = vec![
            obj(1, None, ANNA, 1, ObjectBody::GroupProfile(GroupProfile { name: "Us".into(), ..Default::default() })),
            obj(2, None, ANNA, 1, ObjectBody::MemberProfile(MemberProfile { display_name: "Anna".into(), ..Default::default() })),
            obj(10, None, ANNA, 2, ObjectBody::Post(Post { text: "hello".into() })),
            obj(11, Some(10), BOB, 3, photo()),
            obj(12, Some(10), BOB, 3, ObjectBody::Comment(Comment { text: "nice".into() })),
            obj(13, Some(10), BOB, 3, ObjectBody::Reaction(Reaction { emoji: "+".into() })),
            obj(20, None, ANNA, 4, ObjectBody::TodoList(TodoList { title: "Shop".into() })),
            ticked,
            obj(22, Some(20), ANNA, 5, ObjectBody::TodoItem(TodoItem { text: "eggs".into(), done: true, ..Default::default() })),
            obj(30, None, ANNA, 6, ObjectBody::Note(Note { title: "Plan".into() })),
            obj(31, Some(30), BOB, 7, ObjectBody::NoteUpdate(NoteUpdate { update: vec![1], seq_hint: 1 })),
            obj(pool, None, ANNA, 8, ObjectBody::ExpensePool(ExpensePool { title: "General".into(), archived: false })),
            obj(43, None, ANNA, 8, ObjectBody::ExpensePool(ExpensePool { title: "Ski".into(), archived: false })),
            obj(40, Some(43), ANNA, 9, ObjectBody::Expense(Expense { amount: 100, currency: "EUR".into(), paid_by: ANNA, description: "lift".into(), ..Default::default() })),
            obj(41, Some(43), BOB, 9, ObjectBody::Settlement(Settlement { from: BOB, to: ANNA, amount: 50, currency: "EUR".into(), date: 0 })),
            obj(42, Some(40), ANNA, 9, ObjectBody::TicketShare(TicketShare { holder_name: "x".into(), ..Default::default() })),
            obj(50, None, ANNA, 10, ObjectBody::Event(Event { title: "Dinner".into(), ..Default::default() })),
            obj(60, None, ANNA, 11, ObjectBody::Poll(Poll { question: "When?".into(), ..Default::default() })),
            vote,
            obj(70, None, ANNA, 12, ObjectBody::Message(Message { text: "first".into(), reply_to: None })),
            obj(71, Some(70), BOB, 13, ObjectBody::Message(Message { text: "second".into(), reply_to: None })),
            obj(72, Some(70), BOB, 13, photo()),
            obj(80, None, ANNA, 14, ObjectBody::Venue(Venue { name: "Bar".into(), ..Default::default() })),
            obj(81, Some(80), BOB, 15, ObjectBody::Comment(Comment { text: "good".into() })),
            obj(82, Some(80), BOB, 16, ObjectBody::Reaction(Reaction { emoji: "+".into() })),
            obj(90, None, ANNA, 17, ObjectBody::Album(Album { title: "A".into(), cover_photo_id: None })),
            obj(91, Some(90), ANNA, 18, photo()),
            obj(92, Some(999), ANNA, 18, photo()),
        ];
        let entries = project_group(G, &objects, Some(BOB));
        let seen: Vec<(TimelineKind, Option<Uuid>, Vec<u128>, String)> = entries.iter().map(|e| (e.kind, e.actor, ids_of(e), e.subject_title.clone())).collect();
        let expect = |kind, actor: Option<Uuid>, ids: &[u128], subject: &str| assert!(seen.contains(&(kind, actor, ids.to_vec(), subject.to_owned())), "{kind:?} {ids:?} in {seen:#?}");
        expect(TimelineKind::Post, Some(ANNA), &[10], "");
        expect(TimelineKind::ListCreated, Some(ANNA), &[20], "");
        expect(TimelineKind::TodoAdded, Some(ANNA), &[22, 21], "Shop");
        expect(TimelineKind::TodoTicked, None, &[21], "Shop");
        expect(TimelineKind::NoteCreated, Some(ANNA), &[30], "");
        expect(TimelineKind::NoteEdited, Some(BOB), &[31], "Plan");
        expect(TimelineKind::PoolCreated, Some(ANNA), &[43], "");
        expect(TimelineKind::ExpenseAdded, Some(ANNA), &[40], "Ski");
        expect(TimelineKind::Settled, Some(BOB), &[41], "Ski");
        expect(TimelineKind::EventCreated, Some(ANNA), &[50], "");
        expect(TimelineKind::PollStarted, Some(ANNA), &[60], "");
        expect(TimelineKind::Voted, Some(BOB), &[61], "When?");
        expect(TimelineKind::MessageSent, Some(ANNA), &[70], "");
        expect(TimelineKind::ThreadReply, Some(BOB), &[71], "first");
        expect(TimelineKind::VenueAdded, Some(ANNA), &[80], "");
        expect(TimelineKind::Commented, Some(BOB), &[81], "Bar");
        expect(TimelineKind::Reacted, Some(BOB), &[82], "Bar");
        expect(TimelineKind::AlbumCreated, Some(ANNA), &[90], "");
        expect(TimelineKind::PhotoAdded, Some(ANNA), &[91], "A");
        assert_eq!(entries.len(), 19, "nothing else is activity: {seen:#?}");

        // The post carries what hangs under it; the tick and the vote sit at
        // their last change, the newest entries of all.
        let post = entries.iter().find(|e| e.kind == TimelineKind::Post).unwrap();
        assert_eq!((post.photo_ids.clone(), post.comment_ids.clone()), (vec![Uuid::from_u128(11)], vec![Uuid::from_u128(12)]));
        assert_eq!(post.reactions, vec![ReactionCount { emoji: "+".into(), count: 1, mine: true }]);
        assert!(!post.edited);
        assert_eq!((entries[0].kind, entries[0].at_ms), (TimelineKind::TodoTicked, 3 * HOUR_MS));
        assert_eq!((entries[1].kind, entries[1].at_ms), (TimelineKind::Voted, 2 * HOUR_MS));
        assert!(entries.windows(2).all(|w| w[0].at_ms >= w[1].at_ms), "newest first");
    }

    #[test]
    fn the_filter_the_paging_and_a_subgroup() {
        let sub = Uuid::from_u128(0x6001);
        let mut edited = obj(1, None, ANNA, 10, ObjectBody::Post(Post { text: "one".into() }));
        edited.edited_at_ms = 5 * HOUR_MS;
        let parent = vec![edited, obj(2, None, BOB, 30, ObjectBody::Post(Post { text: "two".into() })), obj(3, None, BOB, 20, ObjectBody::Event(Event { title: "E".into(), ..Default::default() }))];
        let child = vec![obj(4, None, ANNA, 25, ObjectBody::Post(Post { text: "in the subgroup".into() }))];
        let groups = vec![(G, parent), (sub, child)];
        let all = project(&groups, None, &[], 0, 0);
        assert_eq!(all.iter().map(|e| (e.group_id, ids_of(e)[0])).collect::<Vec<_>>(), vec![(G, 2), (sub, 4), (G, 3), (G, 1)], "an edit does not move a post");
        assert!(all[3].edited && !all[0].edited);
        let posts = project(&groups, None, &[TimelineKind::Post], 0, 0);
        assert_eq!(posts.len(), 3);
        assert_eq!(project(&groups, None, &[TimelineKind::Post], 1, 1).iter().map(|e| ids_of(e)[0]).collect::<Vec<_>>(), vec![4]);
        assert!(project(&groups, None, &[], 9, 5).is_empty());
        assert_eq!(project(&groups, None, &[TimelineKind::EventCreated, TimelineKind::Voted], 0, 10).len(), 1);
    }

    #[test]
    fn a_title_is_one_line_of_at_most_eighty_characters() {
        let long = "x".repeat(200);
        let title = title_of(&ObjectBody::Post(Post { text: format!("\n  first line  \nsecond {long}") }));
        assert_eq!(title, "first line");
        let cut = title_of(&ObjectBody::Message(Message { text: long, reply_to: None }));
        assert_eq!(cut.chars().count(), 80);
        assert!(cut.ends_with('…'));
        assert_eq!(type_tag(&ObjectBody::TodoList(TodoList::default())), "TodoList");
    }
}
