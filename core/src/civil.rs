//! Calendar dates without a clock or a time zone database: the proleptic
//! Gregorian calendar over days since the Unix epoch, in UTC. What the
//! calendar derivation, the retention sweep and the export need of dates,
//! computed the same on every device (the core reads no zone; a shell
//! that wants local days says which days it shows).

/// One day in milliseconds.
pub const DAY_MS: i64 = 86_400_000;
/// One hour in milliseconds.
pub const HOUR_MS: i64 = 3_600_000;

/// A calendar date.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Date {
    /// The year.
    pub year: i64,
    /// The month, 1 to 12.
    pub month: u32,
    /// The day of the month, from 1.
    pub day: u32,
}

/// Whether the year has a 29 February.
pub fn is_leap(year: i64) -> bool {
    (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

/// The days of a month.
pub fn days_in_month(year: i64, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        _ => {
            if is_leap(year) {
                29
            } else {
                28
            }
        }
    }
}

impl Date {
    /// The date, when it is one.
    pub fn new(year: i64, month: u32, day: u32) -> Option<Date> {
        ((1..=12).contains(&month) && day >= 1 && day <= days_in_month(year, month)).then_some(Date { year, month, day })
    }

    /// The date of a month and a day in a year, the day brought back to the
    /// month's last when the month is shorter: 29 February is 28 February
    /// in a year without one. What a yearly occurrence falls on.
    pub fn clamped(year: i64, month: u32, day: u32) -> Date {
        let month = month.clamp(1, 12);
        Date { year, month, day: day.clamp(1, days_in_month(year, month)) }
    }

    /// Days since 1970-01-01.
    pub fn to_days(self) -> i64 {
        // Howard Hinnant's `days_from_civil`.
        let y = if self.month <= 2 { self.year - 1 } else { self.year };
        let era = y.div_euclid(400);
        let yoe = y.rem_euclid(400);
        let mp = (i64::from(self.month) + 9) % 12;
        let doy = (153 * mp + 2) / 5 + i64::from(self.day) - 1;
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        era * 146_097 + doe - 719_468
    }

    /// The date of a day count since 1970-01-01.
    pub fn from_days(days: i64) -> Date {
        // Howard Hinnant's `civil_from_days`.
        let z = days + 719_468;
        let era = z.div_euclid(146_097);
        let doe = z.rem_euclid(146_097);
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
        let month = (if mp < 10 { mp + 3 } else { mp - 9 }) as u32;
        let year = yoe + era * 400 + i64::from(month <= 2);
        Date { year, month, day }
    }

    /// The UTC date an instant falls on.
    pub fn of_ms(ms: i64) -> Date {
        Date::from_days(ms.div_euclid(DAY_MS))
    }

    /// Midnight UTC at the start of the date.
    pub fn to_ms(self) -> i64 {
        self.to_days() * DAY_MS
    }

    /// `YYYY-MM-DD`.
    pub fn iso(self) -> String {
        format!("{:04}-{:02}-{:02}", self.year, self.month, self.day)
    }

    /// From `YYYY-MM-DD`, when it names a date.
    pub fn parse(text: &str) -> Option<Date> {
        let mut parts = text.split('-');
        let (y, m, d) = (parts.next()?, parts.next()?, parts.next()?);
        if parts.next().is_some() || y.len() != 4 || m.len() != 2 || d.len() != 2 || !text.bytes().all(|b| b.is_ascii_digit() || b == b'-') {
            return None;
        }
        Date::new(y.parse().ok()?, m.parse().ok()?, d.parse().ok()?)
    }
}

/// The instant `months` calendar months before `ms`, in UTC: the same day
/// of the month and time of day, the day brought back to the month's last
/// when that month is shorter (31 March less one month is 28 or 29
/// February).
pub fn months_before(ms: i64, months: u32) -> i64 {
    let date = Date::of_ms(ms);
    let time_of_day = ms.rem_euclid(DAY_MS);
    let index = date.year * 12 + i64::from(date.month) - 1 - i64::from(months);
    let then = Date::clamped(index.div_euclid(12), index.rem_euclid(12) as u32 + 1, date.day);
    then.to_ms() + time_of_day
}

/// `YYYY-MM-DD HH:MM UTC`, for a person to read.
pub fn stamp(ms: i64) -> String {
    let minutes = ms.rem_euclid(DAY_MS) / 60_000;
    format!("{} {:02}:{:02} UTC", Date::of_ms(ms).iso(), minutes / 60, minutes % 60)
}

/// `YYYY-MM-DDTHH:MM:SSZ` (ISO 8601), for a program to read.
pub fn iso_instant(ms: i64) -> String {
    let seconds = ms.rem_euclid(DAY_MS) / 1000;
    format!("{}T{:02}:{:02}:{:02}Z", Date::of_ms(ms).iso(), seconds / 3600, seconds / 60 % 60, seconds % 60)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days_and_dates_agree_both_ways() {
        assert_eq!(Date::from_days(0), Date { year: 1970, month: 1, day: 1 });
        assert_eq!(Date { year: 1970, month: 1, day: 1 }.to_days(), 0);
        assert_eq!(Date { year: 2000, month: 3, day: 1 }.to_days(), 11_017);
        assert_eq!(Date { year: 2026, month: 11, day: 5 }.to_days(), 20_762);
        assert_eq!(Date::of_ms(1_700_000_000_000), Date { year: 2023, month: 11, day: 14 });
        assert_eq!(Date::of_ms(-1), Date { year: 1969, month: 12, day: 31 }, "before the epoch rounds down");
        for days in (-800_000..800_000).step_by(37) {
            assert_eq!(Date::from_days(days).to_days(), days);
        }
        let mut previous = Date::from_days(-1);
        for days in 0..1500 {
            let date = Date::from_days(days);
            assert!(date > previous, "{date:?} follows {previous:?}");
            assert!(Date::new(date.year, date.month, date.day).is_some());
            previous = date;
        }
    }

    #[test]
    fn leap_years_and_the_clamp() {
        assert!(is_leap(2024) && is_leap(2000) && !is_leap(1900) && !is_leap(2026));
        assert_eq!(days_in_month(2024, 2), 29);
        assert_eq!(days_in_month(2026, 2), 28);
        assert_eq!(Date::clamped(2026, 2, 29), Date { year: 2026, month: 2, day: 28 });
        assert_eq!(Date::clamped(2024, 2, 29), Date { year: 2024, month: 2, day: 29 });
        assert_eq!(Date::clamped(2026, 4, 31), Date { year: 2026, month: 4, day: 30 });
        assert_eq!(Date::new(2026, 2, 29), None);
    }

    #[test]
    fn iso_text_round_trips_and_refuses_what_is_no_date() {
        let date = Date { year: 2026, month: 3, day: 9 };
        assert_eq!(date.iso(), "2026-03-09");
        assert_eq!(Date::parse("2026-03-09"), Some(date));
        for bad in ["2026-3-9", "2026-13-01", "2026-02-30", "20260309", "2026-03-09T00", "", "abcd-ef-gh", "+026-03-09"] {
            assert_eq!(Date::parse(bad), None, "{bad}");
        }
    }

    #[test]
    fn months_before_keeps_the_day_and_the_time_where_it_can() {
        let at = |y, m, d, h: i64| Date { year: y, month: m, day: d }.to_ms() + h * HOUR_MS;
        assert_eq!(months_before(at(2026, 11, 5, 14), 12), at(2025, 11, 5, 14));
        assert_eq!(months_before(at(2026, 3, 31, 9), 1), at(2026, 2, 28, 9));
        assert_eq!(months_before(at(2024, 3, 31, 9), 1), at(2024, 2, 29, 9));
        assert_eq!(months_before(at(2026, 1, 15, 0), 2), at(2025, 11, 15, 0));
        assert_eq!(months_before(at(2026, 1, 15, 0), 0), at(2026, 1, 15, 0));
        assert_eq!(stamp(at(2026, 11, 5, 14) + 7 * 60_000), "2026-11-05 14:07 UTC");
        assert_eq!(iso_instant(at(2026, 11, 5, 14) + 7 * 60_000 + 9_999), "2026-11-05T14:07:09Z");
    }
}
