//! The calendar: a group's events and its members' birthdays over a range,
//! `yearly` expanded, never stored (`docs/01-deappje/06-object-types.md`).
//! The phones mirror what this answers into the system calendar and the
//! browser writes it as `.ics`, so the three never disagree.
//!
//! Two kinds of entry, and a range for each:
//!
//! - **An all-day entry** (a birthday, an event with `all_day`) is a run of
//!   calendar days and belongs to those days wherever the reader is. An
//!   all-day event's `starts` is midnight UTC of its first day and its
//!   `ends` midnight UTC of the day after its last, as a calendar file and
//!   the phones' own calendars count (an `ends` on the first day is one
//!   day all the same); the entry names the days as `first_day` and
//!   `last_day`, both inclusive, and its `ends_ms` is the last day's
//!   midnight. It is matched against the days the caller shows,
//!   `first_day ..= last_day`.
//! - **A timed entry** is a stretch between two instants and is matched
//!   against the instants the caller shows, `from_ms .. to_ms`. Which local
//!   day it falls on is the shell's to say: only the platform knows the
//!   zone.
//!
//! **Yearly.** A yearly event recurs on the month and day of its start in
//! every year from its first, at the same UTC time of day and with the
//! same length; a birthday in every year from the birth year, or in every
//! year when the profile names none. A 29 February falls on 28 February in
//! a year without one (and a day a month does not have on that month's
//! last). `years` counts from the first: the age a birthday brings.

use uuid::Uuid;

use crate::civil::{DAY_MS, Date};
use crate::facade::{ObjectBody, ObjectView};
use crate::types::Geo;

/// What a calendar entry is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Enum))]
#[serde(rename_all = "snake_case")]
pub enum CalendarKind {
    /// An `event` object, or one occurrence of a yearly one.
    Event,
    /// A member's birthday in one year, from their profile.
    Birthday,
}

/// One entry of the calendar: an event, one occurrence of a yearly event,
/// or a member's birthday in one year.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct CalendarEntry {
    /// Names the entry among all of a group's, the same on every device
    /// and at every call: the object's id, with `@<year>` for an
    /// occurrence of a yearly entry. What a mirror keys its copies by.
    pub key: String,
    /// What it is.
    pub kind: CalendarKind,
    /// The event, or the member profile the birthday comes from.
    pub object_id: Uuid,
    /// A birthday only: whose.
    pub user_id: Option<Uuid>,
    /// The event's title; for a birthday the member's display name.
    pub title: String,
    /// Whether it is a run of days rather than a stretch of time.
    pub all_day: bool,
    /// The start: the instant, or midnight UTC of `first_day`.
    pub starts_ms: i64,
    /// The end: the instant, or midnight UTC of `last_day`.
    pub ends_ms: i64,
    /// The first day, `YYYY-MM-DD`: an all-day entry's own; for a timed
    /// one the UTC date of its start.
    pub first_day: String,
    /// The last day, inclusive, likewise.
    pub last_day: String,
    /// Where, if the event says.
    pub location: String,
    /// Where on the map, if the event says.
    pub geo: Option<Geo>,
    /// Whether it is one occurrence of an entry that recurs every year.
    pub yearly: bool,
    /// A yearly entry only: the years since its first (0 on the first); the
    /// age a birthday brings. None for a birthday without a birth year.
    pub years: Option<u32>,
}

/// The range a calendar is asked for: the days shown, and the same range
/// as instants.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Range {
    /// The first day shown.
    pub first_day: Date,
    /// The last day shown, inclusive.
    pub last_day: Date,
    /// The instant the range starts.
    pub from_ms: i64,
    /// The instant the range ends, exclusive.
    pub to_ms: i64,
}

impl Range {
    fn holds_days(&self, first: i64, last: i64) -> bool {
        first <= self.last_day.to_days() && last >= self.first_day.to_days()
    }

    /// A stretch overlaps the range; one of no length is in it at its
    /// instant.
    fn holds_instants(&self, starts: i64, ends: i64) -> bool {
        starts < self.to_ms && (ends > self.from_ms || starts >= self.from_ms)
    }

    /// The years an occurrence that touches the range can start in, given
    /// how many days one lasts.
    fn years(&self, all_day: bool, length_days: i64) -> std::ops::RangeInclusive<i64> {
        let (first, last) = if all_day { (self.first_day.to_days(), self.last_day.to_days()) } else { (self.from_ms.div_euclid(DAY_MS), self.to_ms.div_euclid(DAY_MS)) };
        Date::from_days(first - length_days).year..=Date::from_days(last).year
    }
}

fn event_entries(o: &ObjectView, event: &crate::types::Event, range: &Range, out: &mut Vec<CalendarEntry>) {
    let entry = |key: String, starts_ms: i64, ends_ms: i64, years: Option<u32>| CalendarEntry {
        key,
        kind: CalendarKind::Event,
        object_id: o.id,
        user_id: None,
        title: event.title.clone(),
        all_day: event.all_day,
        starts_ms,
        ends_ms,
        first_day: Date::of_ms(starts_ms).iso(),
        last_day: Date::of_ms(ends_ms).iso(),
        location: event.location.clone(),
        geo: event.geo.clone(),
        yearly: event.yearly,
        years,
    };
    let ends = event.ends.max(event.starts);
    let first = Date::of_ms(event.starts);
    // An all-day event is its days, whatever time its instants carry: from
    // the day of its start to the day that holds the instant before its end
    // (the end is the midnight after the last day), and never fewer than one.
    let (starts, length) = if event.all_day {
        let last = Date::of_ms(ends - 1).to_days().max(first.to_days());
        (first.to_ms(), (last - first.to_days()) * DAY_MS)
    } else {
        (event.starts, ends - event.starts)
    };
    let holds = |starts: i64| if event.all_day { range.holds_days(starts.div_euclid(DAY_MS), (starts + length).div_euclid(DAY_MS)) } else { range.holds_instants(starts, starts + length) };
    if !event.yearly {
        if holds(starts) {
            out.push(entry(o.id.to_string(), starts, starts + length, None));
        }
        return;
    }
    let time_of_day = starts - first.to_ms();
    for year in range.years(event.all_day, length.div_euclid(DAY_MS) + 1) {
        if year < first.year {
            continue;
        }
        let starts = Date::clamped(year, first.month, first.day).to_ms() + time_of_day;
        if holds(starts) {
            out.push(entry(format!("{}@{year}", o.id), starts, starts + length, u32::try_from(year - first.year).ok()));
        }
    }
}

fn birthday_entries(o: &ObjectView, profile: &crate::types::MemberProfile, range: &Range, out: &mut Vec<CalendarEntry>) {
    let Some(birthday) = &profile.birthday else { return };
    if !(1..=12).contains(&birthday.month) || birthday.day == 0 {
        return;
    }
    for year in range.years(true, 1) {
        let born = birthday.year.map(i64::from);
        if born.is_some_and(|b| year < b) {
            continue;
        }
        let day = Date::clamped(year, birthday.month, birthday.day);
        if !range.holds_days(day.to_days(), day.to_days()) {
            continue;
        }
        out.push(CalendarEntry {
            key: format!("{}@{year}", o.id),
            kind: CalendarKind::Birthday,
            object_id: o.id,
            user_id: Some(o.author),
            title: profile.display_name.clone(),
            all_day: true,
            starts_ms: day.to_ms(),
            ends_ms: day.to_ms(),
            first_day: day.iso(),
            last_day: day.iso(),
            location: String::new(),
            geo: None,
            yearly: true,
            years: born.and_then(|b| u32::try_from(year - b).ok()),
        });
    }
}

/// The calendar of a group's objects over a range: by start, and at one
/// start the all-day entries first, then by title and key.
pub fn calendar(objects: &[ObjectView], range: &Range) -> Vec<CalendarEntry> {
    let mut out = Vec::new();
    for o in objects {
        match &o.body {
            ObjectBody::Event(event) => event_entries(o, event, range, &mut out),
            ObjectBody::MemberProfile(profile) => birthday_entries(o, profile, range, &mut out),
            _ => {}
        }
    }
    out.sort_by(|a, b| a.starts_ms.cmp(&b.starts_ms).then_with(|| b.all_day.cmp(&a.all_day)).then_with(|| a.title.cmp(&b.title)).then_with(|| a.key.cmp(&b.key)));
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::civil::HOUR_MS;
    use crate::types::{Birthday, Event, MemberProfile};

    const ANNA: Uuid = Uuid::from_u128(0xA);

    fn day(y: i64, m: u32, d: u32) -> Date {
        Date::new(y, m, d).expect("a date")
    }

    fn at(y: i64, m: u32, d: u32, h: i64) -> i64 {
        day(y, m, d).to_ms() + h * HOUR_MS
    }

    fn range(first: Date, last: Date) -> Range {
        Range { first_day: first, last_day: last, from_ms: first.to_ms(), to_ms: last.to_ms() + DAY_MS }
    }

    fn event(id: u128, e: Event) -> ObjectView {
        ObjectView { id: Uuid::from_u128(id), parent_id: None, author: ANNA, authored_at_ms: 0, edited_at_ms: 0, seq: 1, pending: false, body: ObjectBody::Event(e) }
    }

    fn profile(id: u128, user: Uuid, name: &str, birthday: Option<Birthday>) -> ObjectView {
        ObjectView { id: Uuid::from_u128(id), parent_id: None, author: user, authored_at_ms: 0, edited_at_ms: 0, seq: 1, pending: false, body: ObjectBody::MemberProfile(MemberProfile { display_name: name.into(), avatar: Vec::new(), birthday }) }
    }

    fn keys(entries: &[CalendarEntry]) -> Vec<&str> {
        entries.iter().map(|e| e.key.as_str()).collect()
    }

    #[test]
    fn a_timed_event_is_matched_by_its_instants() {
        let dinner = event(1, Event { title: "Dinner".into(), starts: at(2026, 11, 5, 18), ends: at(2026, 11, 5, 21), ..Default::default() });
        let id = dinner.id.to_string();
        let objects = vec![dinner];
        let on = |first, last| calendar(&objects, &range(first, last));
        let found = on(day(2026, 11, 5), day(2026, 11, 5));
        assert_eq!(keys(&found), vec![id.as_str()]);
        assert_eq!((found[0].kind, found[0].all_day, found[0].yearly, found[0].years), (CalendarKind::Event, false, false, None));
        assert_eq!((found[0].starts_ms, found[0].ends_ms), (at(2026, 11, 5, 18), at(2026, 11, 5, 21)));
        assert_eq!((found[0].first_day.as_str(), found[0].last_day.as_str()), ("2026-11-05", "2026-11-05"));
        assert!(on(day(2026, 11, 6), day(2026, 11, 30)).is_empty());
        assert!(on(day(2026, 11, 1), day(2026, 11, 4)).is_empty());
        // A range that is instants only: an evening in a zone west of UTC.
        let evening = Range { first_day: day(2026, 11, 5), last_day: day(2026, 11, 5), from_ms: at(2026, 11, 5, 21), to_ms: at(2026, 11, 6, 5) };
        assert!(calendar(&objects, &evening).is_empty(), "it ended as the range began");
        let during = Range { from_ms: at(2026, 11, 5, 20), ..evening };
        assert_eq!(calendar(&objects, &during).len(), 1);
        // No length: in the range at its instant.
        let moment = vec![event(2, Event { title: "Go".into(), starts: at(2026, 11, 5, 0), ends: at(2026, 11, 5, 0), ..Default::default() })];
        assert_eq!(calendar(&moment, &range(day(2026, 11, 5), day(2026, 11, 5))).len(), 1);
        assert!(calendar(&moment, &range(day(2026, 11, 4), day(2026, 11, 4))).is_empty());
    }

    #[test]
    fn an_all_day_event_is_its_days_whatever_the_instants_of_the_range() {
        let trip = event(1, Event { title: "Trip".into(), starts: at(2026, 12, 24, 0), ends: at(2026, 12, 27, 0), all_day: true, ..Default::default() });
        let objects = vec![trip];
        // A reader eight hours west of UTC showing 23 December: its instants
        // run into the 24th in UTC, its days do not.
        let west = Range { first_day: day(2026, 12, 23), last_day: day(2026, 12, 23), from_ms: at(2026, 12, 23, 8), to_ms: at(2026, 12, 24, 8) };
        assert!(calendar(&objects, &west).is_empty());
        let found = calendar(&objects, &range(day(2026, 12, 26), day(2026, 12, 31)));
        assert_eq!(found.len(), 1);
        assert_eq!((found[0].first_day.as_str(), found[0].last_day.as_str(), found[0].all_day), ("2026-12-24", "2026-12-26", true));
        assert_eq!((found[0].starts_ms, found[0].ends_ms), (at(2026, 12, 24, 0), at(2026, 12, 26, 0)));
        assert!(calendar(&objects, &range(day(2026, 12, 27), day(2026, 12, 31))).is_empty());
        // One day: the end is the next midnight. An end on the day itself
        // (a value written before the rule was settled) is one day too.
        for ends in [at(2026, 12, 25, 0), at(2026, 12, 24, 0)] {
            let one = vec![event(2, Event { title: "Day".into(), starts: at(2026, 12, 24, 0), ends, all_day: true, ..Default::default() })];
            let found = calendar(&one, &range(day(2026, 12, 1), day(2026, 12, 31)));
            assert_eq!((found[0].first_day.as_str(), found[0].last_day.as_str()), ("2026-12-24", "2026-12-24"));
        }
    }

    #[test]
    fn yearly_events_recur_from_their_first_year_on() {
        let party = event(1, Event { title: "Party".into(), starts: at(2024, 2, 29, 20), ends: at(2024, 3, 1, 2), yearly: true, ..Default::default() });
        let id = party.id;
        let objects = vec![party];
        let found = calendar(&objects, &range(day(2023, 1, 1), day(2028, 12, 31)));
        assert_eq!(keys(&found), [2024, 2025, 2026, 2027, 2028].map(|y| format!("{id}@{y}")).iter().map(String::as_str).collect::<Vec<_>>());
        assert_eq!(found.iter().map(|e| e.years).collect::<Vec<_>>(), (0..5).map(Some).collect::<Vec<_>>());
        assert_eq!((found[1].starts_ms, found[1].ends_ms), (at(2025, 2, 28, 20), at(2025, 3, 1, 2)), "28 February where there is no 29th, the same length");
        assert_eq!(found[4].starts_ms, at(2028, 2, 29, 20));
        assert!(found.iter().all(|e| e.yearly && !e.all_day));
        // An occurrence that began before the range and runs into it.
        let night = Range { first_day: day(2026, 3, 1), last_day: day(2026, 3, 1), from_ms: at(2026, 3, 1, 0), to_ms: at(2026, 3, 2, 0) };
        assert_eq!(keys(&calendar(&objects, &night)), vec![format!("{id}@2026").as_str()]);

        let anniversary = vec![event(2, Event { title: "Oma".into(), starts: at(1950, 12, 31, 0), ends: at(1951, 1, 2, 0), all_day: true, yearly: true, ..Default::default() })];
        let found = calendar(&anniversary, &range(day(2027, 1, 1), day(2027, 1, 31)));
        assert_eq!(found.len(), 1, "the occurrence of 2026 runs into 1 January 2027");
        assert_eq!((found[0].first_day.as_str(), found[0].last_day.as_str(), found[0].years), ("2026-12-31", "2027-01-01", Some(76)));
    }

    #[test]
    fn birthdays_come_from_the_profiles_with_the_age_where_the_year_is_known() {
        let objects = vec![
            profile(1, ANNA, "Anna", Some(Birthday { month: 11, day: 5, year: Some(1990) })),
            profile(2, Uuid::from_u128(0xB), "Bob", Some(Birthday { month: 2, day: 29, year: None })),
            profile(3, Uuid::from_u128(0xC), "Cas", None),
            profile(4, Uuid::from_u128(0xD), "Dee", Some(Birthday { month: 6, day: 1, year: Some(2027) })),
        ];
        let found = calendar(&objects, &range(day(2026, 1, 1), day(2026, 12, 31)));
        assert_eq!(found.iter().map(|e| (e.title.as_str(), e.first_day.as_str(), e.years, e.user_id)).collect::<Vec<_>>(), vec![("Bob", "2026-02-28", None, Some(Uuid::from_u128(0xB))), ("Anna", "2026-11-05", Some(36), Some(ANNA))]);
        assert!(found.iter().all(|e| e.kind == CalendarKind::Birthday && e.all_day && e.yearly && e.first_day == e.last_day));
        assert_eq!(found[1].key, format!("{}@2026", Uuid::from_u128(1)));
        let leap = calendar(&objects, &range(day(2028, 2, 1), day(2028, 2, 29)));
        assert_eq!(leap.iter().map(|e| e.first_day.as_str()).collect::<Vec<_>>(), vec!["2028-02-29"]);
        assert!(calendar(&objects, &range(day(1989, 1, 1), day(1989, 12, 31))).iter().all(|e| e.title == "Bob"), "nobody has a birthday before they are born");
        assert_eq!(calendar(&objects, &range(day(2027, 6, 1), day(2027, 6, 1)))[0].years, Some(0));
    }

    #[test]
    fn entries_sort_by_start_with_the_all_day_ones_first() {
        let objects = vec![
            event(1, Event { title: "Zed".into(), starts: at(2026, 11, 5, 0), ends: at(2026, 11, 5, 1), ..Default::default() }),
            event(2, Event { title: "Day".into(), starts: at(2026, 11, 5, 0), ends: at(2026, 11, 6, 0), all_day: true, ..Default::default() }),
            profile(3, ANNA, "Anna", Some(Birthday { month: 11, day: 5, year: None })),
            event(4, Event { title: "Early".into(), starts: at(2026, 11, 4, 9), ends: at(2026, 11, 4, 10), ..Default::default() }),
        ];
        let found = calendar(&objects, &range(day(2026, 11, 1), day(2026, 11, 30)));
        assert_eq!(found.iter().map(|e| e.title.as_str()).collect::<Vec<_>>(), vec!["Early", "Anna", "Day", "Zed"]);
    }
}
