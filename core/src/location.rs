//! Live location (`docs/01-deappje/08-map.md`, "Live location"): the
//! rules a sharing phone and a showing device follow, as pure functions.
//!
//! - **A fix is written** when its member's phone shares in the group, at
//!   most once a minute and only once it is at least 50 metres from the
//!   position it last wrote (L3); the first fix of a share is always
//!   written. The minute is between the fixes' own times, so a fix the
//!   phone took earlier than the last one written is never written.
//! - **A position is shown** while its `until` is ahead, and only as the
//!   position of the member whose object id it is (`ids::location`): a
//!   value under another member's id is nobody's.
//! - **A position is cleared** by any device that holds it more than an
//!   hour past its `until`, the first to notice (L5); its own phone
//!   clears it at `until`.
//!
//! The distance is the haversine over a sphere of the Earth's mean radius:
//! good to well under a metre at 50, and it is only ever asked of the
//! phone that decides, so no two devices need the same last digit.

use uuid::Uuid;

use crate::schema::Document;
use crate::types::{Geo, Location};

/// The least time between two positions written, in milliseconds.
pub const MIN_INTERVAL_MS: i64 = 60_000;
/// The least distance from the last position written, in metres.
pub const MIN_DISTANCE_M: f64 = 50.0;
/// How long past its `until` a position may stay on a device that is not
/// its member's before that device deletes it.
pub const STALE_AFTER_MS: i64 = 60 * 60 * 1000;
/// The longest a share may run (L2: 15 minutes, an hour or 8 hours).
pub const MAX_SHARE_MS: i64 = 8 * 60 * 60 * 1000;
/// What `share_location` allows above `MAX_SHARE_MS`: the shell reads the
/// clock a moment before the core does.
pub const SHARE_SLACK_MS: i64 = 60_000;

/// The Earth's mean radius, metres.
const EARTH_RADIUS_M: f64 = 6_371_008.8;

/// The distance between two positions, metres.
pub fn distance_m(a: &Geo, b: &Geo) -> f64 {
    let (lat1, lat2) = (a.lat.to_radians(), b.lat.to_radians());
    let d_lat = lat2 - lat1;
    let d_lng = (b.lng - a.lng).to_radians();
    let h = (d_lat / 2.0).sin().powi(2) + lat1.cos() * lat2.cos() * (d_lng / 2.0).sin().powi(2);
    2.0 * EARTH_RADIUS_M * h.sqrt().min(1.0).asin()
}

/// Whether a fix taken at `at_ms` is written, given the position last
/// written and when it was taken (none: the share's first fix).
pub fn due(last: Option<(&Geo, i64)>, fix: &Geo, at_ms: i64) -> bool {
    match last {
        None => true,
        Some((geo, recorded_at)) => at_ms - recorded_at >= MIN_INTERVAL_MS && distance_m(geo, fix) >= MIN_DISTANCE_M,
    }
}

/// Whether a position is past its end at `now_ms`: shown nowhere.
pub fn ended(position: &Location, now_ms: i64) -> bool {
    now_ms >= position.until
}

/// Whether a device that is not its member's deletes the position at
/// `now_ms`: more than an hour past its end.
pub fn stale(position: &Location, now_ms: i64) -> bool {
    now_ms > position.until.saturating_add(STALE_AFTER_MS)
}

/// A position to show now.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct LiveLocation {
    /// Whose position it is.
    pub user_id: Uuid,
    /// Where they were.
    pub geo: Geo,
    /// How far off the fix may be, in metres, as their phone said.
    pub accuracy_m: f64,
    /// When the fix was taken, milliseconds since the epoch.
    pub recorded_at_ms: i64,
    /// How old the fix is now, milliseconds: what the pin says ("2 min
    /// ago"). A still phone writes nothing, so an old fix may be a phone
    /// that has not moved.
    pub age_ms: i64,
    /// When their sharing ends, milliseconds since the epoch.
    pub until_ms: i64,
    /// Whether it is the signed-in user's own.
    pub mine: bool,
}

/// The positions to show now among a group's: each under the id of the
/// member who wrote it, before its end, in user id order.
pub fn live(group_id: Uuid, positions: impl IntoIterator<Item = (Uuid, Document<Location>)>, me: Option<Uuid>, now_ms: i64) -> Vec<LiveLocation> {
    let mut out: Vec<LiveLocation> = positions
        .into_iter()
        .filter(|(id, doc)| *id == crate::ids::location(group_id, doc.meta.author) && !ended(&doc.body, now_ms))
        .filter_map(|(_, doc)| {
            let geo = doc.body.geo.clone()?;
            Some(LiveLocation {
                user_id: doc.meta.author,
                geo,
                accuracy_m: doc.body.accuracy_m,
                recorded_at_ms: doc.body.recorded_at,
                age_ms: (now_ms - doc.body.recorded_at).max(0),
                until_ms: doc.body.until,
                mine: Some(doc.meta.author) == me,
            })
        })
        .collect();
    out.sort_by_key(|l| l.user_id);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(lat: f64, lng: f64) -> Geo {
        Geo { lat, lng }
    }

    /// A latitude this many metres north of 52°N, along the meridian.
    fn north(metres: f64) -> f64 {
        52.0 + (metres / EARTH_RADIUS_M).to_degrees()
    }

    #[test]
    fn distances_are_metres_on_the_ground() {
        let here = at(52.0, 5.0);
        assert!(distance_m(&here, &here).abs() < 1e-9);
        assert!((distance_m(&here, &at(north(50.0), 5.0)) - 50.0).abs() < 0.01);
        // A degree of longitude at 52°N is about 68.5 km.
        assert!((distance_m(&here, &at(52.0, 6.0)) - 68_458.0).abs() < 1.0);
        assert!((distance_m(&at(0.0, 0.0), &at(0.0, 180.0)) - std::f64::consts::PI * EARTH_RADIUS_M).abs() < 1.0, "half the world");
    }

    #[test]
    fn a_fix_is_written_after_a_minute_and_fifty_metres() {
        let last = at(52.0, 5.0);
        let t = 1_000_000;
        assert!(due(None, &last, t), "the first fix of a share");
        let far = at(north(60.0), 5.0);
        let near = at(north(40.0), 5.0);
        assert!(!due(Some((&last, t)), &far, t + MIN_INTERVAL_MS - 1), "within the minute");
        assert!(!due(Some((&last, t)), &near, t + 10 * MIN_INTERVAL_MS), "less than 50 metres");
        assert!(due(Some((&last, t)), &far, t + MIN_INTERVAL_MS), "both");
        assert!(due(Some((&last, t)), &at(north(50.001), 5.0), t + MIN_INTERVAL_MS), "50 metres is enough");
        assert!(!due(Some((&last, t)), &far, t - 5 * MIN_INTERVAL_MS), "a fix older than the one written");
    }

    #[test]
    fn a_position_ends_at_until_and_goes_an_hour_after() {
        let p = Location { geo: Some(at(52.0, 5.0)), accuracy_m: 5.0, recorded_at: 10, until: 1_000 };
        assert!(!ended(&p, 999));
        assert!(ended(&p, 1_000));
        assert!(!stale(&p, 1_000 + STALE_AFTER_MS));
        assert!(stale(&p, 1_001 + STALE_AFTER_MS));
    }

    #[test]
    fn only_a_members_own_position_before_its_end_is_shown() {
        let (g, anna, bob) = (Uuid::from_u128(1), Uuid::from_u128(2), Uuid::from_u128(3));
        let position = |author: Uuid, until: i64| Document::new(author, 5, Location { geo: Some(at(52.0, 5.0)), accuracy_m: 8.0, recorded_at: 100, until });
        let shown = live(
            g,
            vec![
                (crate::ids::location(g, bob), position(bob, 1_000)),
                (crate::ids::location(g, anna), position(anna, 1_000)),
                // Written under Anna's id by Bob: nobody's.
                (crate::ids::location(g, anna), position(bob, 1_000)),
                (crate::ids::location(g, Uuid::from_u128(4)), position(Uuid::from_u128(4), 400)),
            ],
            Some(anna),
            400,
        );
        assert_eq!(shown.iter().map(|l| (l.user_id, l.mine, l.age_ms, l.until_ms)).collect::<Vec<_>>(), vec![(anna, true, 300, 1_000), (bob, false, 300, 1_000)]);
    }
}
