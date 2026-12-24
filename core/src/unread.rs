//! Unread counts: what changed in a group since this device last looked,
//! per section of the group's screen (`docs/01-deappje/07-shells.md`).
//! Derived, and the only derivation with a memory: the markers are this
//! device's own, kept in its storage and never synced, so two devices of
//! one user each have their own unread.
//!
//! A marker is a seq of the group's log, per section: everything through
//! it has been seen. The seq, not a time: a row an offline device wrote
//! hours ago arrives with a new seq and is news here, whatever its clock
//! said. An object counts as unread in its section when
//!
//! - its row's seq is above the section's marker, and the row is not this
//!   device's own write (a pending one, or one the server accepted from
//!   it: the device remembers those seqs until the markers pass them);
//! - someone else made it, or it is of a type anyone may edit (a todo
//!   item, an event, an expense: not a post, a comment or a message) and
//!   was edited since it was made;
//! - it is not a reaction (a reaction is seen where it is, it is not
//!   news), a profile or an invite's secret.
//!
//! An object's section is that of the root it hangs under: a comment on a
//! photo of an album is Photos, a photo under a message is Chat.
//!
//! A group has no markers until the device holds it (a holder of its log):
//! until then nothing counts, and at that moment every section is marked
//! seen, so the history a new device catches up on is not news.

use std::collections::BTreeMap;

use uuid::Uuid;

use crate::facade::{ObjectBody, ObjectView};
use crate::message;
use crate::schema::{Message as _, ObjectType};

/// The sections of a group's screen, in the order the shells show them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Enum))]
#[serde(rename_all = "snake_case")]
pub enum GroupSection {
    /// Posts and what hangs under them.
    Timeline,
    /// Messages and what hangs under them.
    Chat,
    /// Albums and their photos.
    Photos,
    /// Todo lists and their items.
    Lists,
    /// Notes and their editing sessions.
    Notes,
    /// Events.
    Calendar,
    /// Polls and votes.
    Polls,
    /// Pools, expenses, settlements, ticket shares.
    Money,
    /// Venues.
    Places,
}

impl GroupSection {
    /// Every section, in order.
    pub const ALL: [GroupSection; 9] = [GroupSection::Timeline, GroupSection::Chat, GroupSection::Photos, GroupSection::Lists, GroupSection::Notes, GroupSection::Calendar, GroupSection::Polls, GroupSection::Money, GroupSection::Places];

    fn number(self) -> u32 {
        self as u32
    }

    fn from_number(n: u32) -> Option<GroupSection> {
        GroupSection::ALL.get(n as usize).copied()
    }

    /// The section a root object of the type opens, or a child of the type
    /// belongs to when its root is not held.
    fn of_type(object_type: ObjectType) -> Option<GroupSection> {
        match object_type {
            ObjectType::Post => Some(GroupSection::Timeline),
            ObjectType::Message => Some(GroupSection::Chat),
            ObjectType::Album | ObjectType::Photo => Some(GroupSection::Photos),
            ObjectType::TodoList | ObjectType::TodoItem => Some(GroupSection::Lists),
            ObjectType::Note | ObjectType::NoteUpdate => Some(GroupSection::Notes),
            ObjectType::Event => Some(GroupSection::Calendar),
            ObjectType::Poll | ObjectType::Vote => Some(GroupSection::Polls),
            ObjectType::ExpensePool | ObjectType::Expense | ObjectType::Settlement | ObjectType::TicketShare => Some(GroupSection::Money),
            ObjectType::Venue => Some(GroupSection::Places),
            // A position is where someone is now, not something the group
            // made (`08-map.md`, L7): it counts nowhere.
            ObjectType::GroupProfile | ObjectType::MemberProfile | ObjectType::InviteSecret | ObjectType::Comment | ObjectType::Reaction | ObjectType::Location => None,
        }
    }
}

/// How many objects of one section are unread.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct SectionUnread {
    /// The section.
    pub section: GroupSection,
    /// How many.
    pub count: u32,
}

/// A group's unread counts.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct GroupUnread {
    /// The group.
    pub group_id: Uuid,
    /// The sum over its sections.
    pub total: u32,
    /// Every section in order, zeros included.
    pub sections: Vec<SectionUnread>,
}

impl GroupUnread {
    /// Nothing unread.
    pub fn none(group_id: Uuid) -> GroupUnread {
        GroupUnread { group_id, total: 0, sections: GroupSection::ALL.iter().map(|s| SectionUnread { section: *s, count: 0 }).collect() }
    }
}

message! {
    MarkerRecord, key 1 {
        1 => section: u32,
        2 => seq: i64,
    }
}

message! {
    OwnRecord, key 1 {
        1 => id: Uuid,
        2 => seq: i64,
    }
}

message! {
    SeenRecord {
        1 => markers: Vec<MarkerRecord>,
        2 => own: Vec<OwnRecord>,
    }
}

/// What this device has seen of one group: a marker per section, and the
/// seqs of its own accepted writes above them.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Seen {
    markers: BTreeMap<GroupSection, i64>,
    own: BTreeMap<Uuid, i64>,
}

impl Seen {
    /// Everything through `seq` seen in every section.
    pub fn all_at(seq: i64) -> Seen {
        Seen { markers: GroupSection::ALL.iter().map(|s| (*s, seq)).collect(), own: BTreeMap::new() }
    }

    /// The marker of a section; 0 before it was ever marked.
    pub fn marker(&self, section: GroupSection) -> i64 {
        self.markers.get(&section).copied().unwrap_or(0)
    }

    /// The lowest marker of all: nothing at or below it can be unread.
    pub fn lowest(&self) -> i64 {
        GroupSection::ALL.iter().map(|s| self.marker(*s)).min().unwrap_or(0)
    }

    /// Marks a section, or every section, seen through `seq`. A marker
    /// never goes back. Own writes every marker has passed are forgotten.
    pub fn mark(&mut self, section: Option<GroupSection>, seq: i64) {
        for s in GroupSection::ALL.iter().filter(|s| section.is_none_or(|only| only == **s)) {
            let marker = self.markers.entry(*s).or_insert(0);
            *marker = (*marker).max(seq);
        }
        let lowest = self.lowest();
        self.own.retain(|_, seq| *seq > lowest);
    }

    /// Remembers that the row of `id` at `seq` is this device's own write.
    pub fn wrote(&mut self, id: Uuid, seq: i64) {
        self.own.insert(id, seq);
    }

    /// Forgets the own writes that are no longer what the device holds:
    /// `seq_of` is the seq of the live row of an id, if there is one.
    pub fn prune(&mut self, seq_of: impl Fn(Uuid) -> Option<i64>) {
        self.own.retain(|id, seq| seq_of(*id) == Some(*seq));
    }

    /// The bytes kept in the device's storage.
    pub fn encode(&self) -> Vec<u8> {
        SeenRecord {
            markers: self.markers.iter().map(|(s, seq)| MarkerRecord { section: s.number(), seq: *seq }).collect(),
            own: self.own.iter().map(|(id, seq)| OwnRecord { id: *id, seq: *seq }).collect(),
        }
        .encode()
    }

    /// From the bytes kept; none when they are not a record (the device
    /// then starts with everything seen).
    pub fn decode(bytes: &[u8]) -> Option<Seen> {
        let record = SeenRecord::decode(bytes).ok()?;
        Some(Seen { markers: record.markers.iter().filter_map(|m| Some((GroupSection::from_number(m.section)?, m.seq))).collect(), own: record.own.iter().map(|o| (o.id, o.seq)).collect() })
    }
}

/// The section an object belongs to: its root's, or its own type's when
/// the root is not held.
pub fn section_of(o: &ObjectView, by_id: &BTreeMap<Uuid, &ObjectView>) -> Option<GroupSection> {
    let mut at = o;
    // A parent chain is short; the bound only stops a cycle a hostile
    // writer could make.
    for _ in 0..32 {
        match at.parent_id.and_then(|p| by_id.get(&p).copied()) {
            Some(parent) => at = parent,
            None => break,
        }
    }
    if at.parent_id.is_none() { GroupSection::of_type(at.body.object_type()) } else { GroupSection::of_type(o.body.object_type()) }
}

/// The unread counts of a group's objects for the signed-in user `me`,
/// against what this device has seen; nothing counts without markers.
pub fn count(group_id: Uuid, objects: &[ObjectView], me: Option<Uuid>, seen: Option<&Seen>) -> GroupUnread {
    let mut out = GroupUnread::none(group_id);
    let Some(seen) = seen else { return out };
    let by_id: BTreeMap<Uuid, &ObjectView> = objects.iter().map(|o| (o.id, o)).collect();
    for o in objects {
        let object_type = o.body.object_type();
        if o.pending || o.seq <= 0 || matches!(o.body, ObjectBody::Reaction(_)) || seen.own.get(&o.id) == Some(&o.seq) {
            continue;
        }
        let by_another = Some(o.author) != me;
        let edited_by_anyone = o.edited_at_ms > o.authored_at_ms && !crate::facade::author_owned(object_type);
        if !(by_another || edited_by_anyone) {
            continue;
        }
        let Some(section) = section_of(o, &by_id) else { continue };
        if o.seq > seen.marker(section) {
            out.sections[section.number() as usize].count += 1;
            out.total += 1;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::*;

    const G: Uuid = Uuid::from_u128(0x6000);
    const ME: Uuid = Uuid::from_u128(0xA);
    const BOB: Uuid = Uuid::from_u128(0xB);

    fn obj(id: u128, parent: Option<u128>, author: Uuid, seq: i64, body: ObjectBody) -> ObjectView {
        ObjectView { id: Uuid::from_u128(id), parent_id: parent.map(Uuid::from_u128), author, authored_at_ms: 10, edited_at_ms: 10, seq, pending: false, body }
    }

    fn counts(u: &GroupUnread) -> Vec<(GroupSection, u32)> {
        u.sections.iter().filter(|s| s.count > 0).map(|s| (s.section, s.count)).collect()
    }

    fn photo() -> ObjectBody {
        ObjectBody::Photo(Photo { width: 1, height: 1, ..Default::default() })
    }

    #[test]
    fn every_object_counts_in_the_section_of_its_root() {
        let objects = vec![
            obj(1, None, BOB, 1, ObjectBody::Post(Post { text: "p".into() })),
            obj(2, Some(1), BOB, 2, photo()),
            obj(3, Some(1), BOB, 3, ObjectBody::Comment(Comment { text: "c".into() })),
            obj(4, Some(1), BOB, 4, ObjectBody::Reaction(Reaction { emoji: "+".into() })),
            obj(5, None, BOB, 5, ObjectBody::Message(Message { text: "m".into(), reply_to: None })),
            obj(6, Some(5), BOB, 6, ObjectBody::Message(Message { text: "reply".into(), reply_to: None })),
            obj(7, Some(6), BOB, 7, photo()),
            obj(8, None, BOB, 8, ObjectBody::Album(Album { title: "a".into(), cover_photo_id: None })),
            obj(9, Some(8), BOB, 9, photo()),
            obj(10, Some(9), BOB, 10, ObjectBody::Comment(Comment { text: "c".into() })),
            obj(11, None, BOB, 11, ObjectBody::TodoList(TodoList { title: "l".into() })),
            obj(12, Some(11), BOB, 12, ObjectBody::TodoItem(TodoItem { text: "i".into(), ..Default::default() })),
            obj(13, None, BOB, 13, ObjectBody::Note(Note { title: "n".into() })),
            obj(14, Some(13), BOB, 14, ObjectBody::NoteUpdate(NoteUpdate { update: vec![1], seq_hint: 0 })),
            obj(15, None, BOB, 15, ObjectBody::Event(Event { title: "e".into(), ..Default::default() })),
            obj(16, None, BOB, 16, ObjectBody::Poll(Poll { question: "q".into(), ..Default::default() })),
            obj(17, Some(16), BOB, 17, ObjectBody::Vote(Vote::default())),
            obj(18, None, BOB, 18, ObjectBody::ExpensePool(ExpensePool { title: "p".into(), archived: false })),
            obj(19, Some(18), BOB, 19, ObjectBody::Expense(Expense::default())),
            obj(20, Some(19), BOB, 20, ObjectBody::TicketShare(TicketShare::default())),
            obj(21, Some(18), BOB, 21, ObjectBody::Settlement(Settlement::default())),
            obj(22, None, BOB, 22, ObjectBody::Venue(Venue { name: "v".into(), ..Default::default() })),
            obj(23, Some(22), BOB, 23, ObjectBody::Comment(Comment { text: "c".into() })),
            obj(24, None, BOB, 24, ObjectBody::GroupProfile(GroupProfile { name: "g".into(), ..Default::default() })),
            obj(25, None, BOB, 25, ObjectBody::MemberProfile(MemberProfile { display_name: "b".into(), ..Default::default() })),
            obj(26, None, BOB, 26, ObjectBody::InviteSecret(InviteSecret::default())),
            // Its parent is not held: a todo item is Lists all the same, a comment nowhere.
            obj(27, Some(999), BOB, 27, ObjectBody::TodoItem(TodoItem { text: "i".into(), ..Default::default() })),
            obj(28, Some(999), BOB, 28, ObjectBody::Comment(Comment { text: "c".into() })),
        ];
        let unread = count(G, &objects, Some(ME), Some(&Seen::default()));
        assert_eq!(
            counts(&unread),
            vec![(GroupSection::Timeline, 3), (GroupSection::Chat, 3), (GroupSection::Photos, 3), (GroupSection::Lists, 3), (GroupSection::Notes, 2), (GroupSection::Calendar, 1), (GroupSection::Polls, 2), (GroupSection::Money, 4), (GroupSection::Places, 2)]
        );
        assert_eq!(unread.total, 23);
        assert_eq!(unread.sections.len(), 9, "every section, zeros included");
        assert_eq!(count(G, &objects, Some(ME), None), GroupUnread::none(G), "no markers yet: nothing is news");
    }

    #[test]
    fn a_marker_is_per_section_and_never_goes_back() {
        let objects = vec![
            obj(1, None, BOB, 5, ObjectBody::Post(Post { text: "p".into() })),
            obj(2, None, BOB, 6, ObjectBody::Message(Message { text: "m".into(), reply_to: None })),
            obj(3, None, BOB, 9, ObjectBody::Message(Message { text: "m".into(), reply_to: None })),
        ];
        let mut seen = Seen::all_at(4);
        assert_eq!(counts(&count(G, &objects, Some(ME), Some(&seen))), vec![(GroupSection::Timeline, 1), (GroupSection::Chat, 2)]);
        seen.mark(Some(GroupSection::Chat), 6);
        assert_eq!(counts(&count(G, &objects, Some(ME), Some(&seen))), vec![(GroupSection::Timeline, 1), (GroupSection::Chat, 1)]);
        seen.mark(Some(GroupSection::Chat), 2);
        assert_eq!(seen.marker(GroupSection::Chat), 6);
        seen.mark(None, 9);
        assert_eq!(count(G, &objects, Some(ME), Some(&seen)).total, 0);
        assert_eq!(Seen::decode(&seen.encode()), Some(seen));
    }

    #[test]
    fn my_own_writes_are_not_news_and_another_edit_of_my_object_is() {
        let mine = obj(1, None, ME, 5, ObjectBody::Message(Message { text: "m".into(), reply_to: None }));
        let mut ticked = obj(2, Some(9), ME, 6, ObjectBody::TodoItem(TodoItem { text: "i".into(), done: true, ..Default::default() }));
        ticked.edited_at_ms = 20;
        let mut edited_post = obj(3, None, ME, 7, ObjectBody::Post(Post { text: "p".into() }));
        edited_post.edited_at_ms = 20;
        let mut bobs = obj(4, Some(9), BOB, 8, ObjectBody::TodoItem(TodoItem { text: "j".into(), done: true, ..Default::default() }));
        bobs.edited_at_ms = 20;
        let mut waiting = obj(5, None, BOB, 3, ObjectBody::Event(Event { title: "e".into(), ..Default::default() }));
        waiting.pending = true;
        let objects = vec![mine, ticked, edited_post, bobs, waiting, obj(9, None, ME, 1, ObjectBody::TodoList(TodoList { title: "l".into() }))];
        let mut seen = Seen::all_at(0);
        // My message and my post (only I edit a post) are mine; my item was
        // edited by someone; Bob's item is Bob's; the pending edit is mine.
        assert_eq!(counts(&count(G, &objects, Some(ME), Some(&seen))), vec![(GroupSection::Lists, 2)]);
        // This device ticked both: the server accepted its writes at 6 and 8.
        seen.wrote(Uuid::from_u128(2), 6);
        seen.wrote(Uuid::from_u128(4), 8);
        assert_eq!(count(G, &objects, Some(ME), Some(&seen)).total, 0);
        assert_eq!(Seen::decode(&seen.encode()), Some(seen.clone()));
        // Bob's item moves on to seq 12 by someone else: news again, and the
        // remembered write is dropped.
        let mut later = objects.clone();
        later[3].seq = 12;
        assert_eq!(counts(&count(G, &later, Some(ME), Some(&seen))), vec![(GroupSection::Lists, 1)]);
        seen.prune(|id| later.iter().find(|o| o.id == id).map(|o| o.seq));
        assert_eq!(seen.own.keys().copied().collect::<Vec<_>>(), vec![Uuid::from_u128(2)]);
        // Marking past a remembered write forgets it.
        seen.mark(None, 6);
        assert!(seen.own.is_empty());
        assert_eq!(Seen::decode(&[0xff]), None);
    }
}
