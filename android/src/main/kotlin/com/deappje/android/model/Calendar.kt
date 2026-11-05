package com.deappje.android.model

import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.YearMonth
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit
import kotlinx.coroutines.flow.update
import uniffi.deappje_core.CalendarEntry
import uniffi.deappje_core.CalendarKind
import uniffi.deappje_core.Event
import uniffi.deappje_core.Geo
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/**
 * One entry of the calendar as the core derives it (`Core.calendar`): an
 * event, one year's occurrence of a yearly one, or a member's birthday.
 */
data class CalendarRow(
    /** Stable per occurrence: what the mirror into the phone's calendar keys its copy by. */
    val key: String,
    val kind: CalendarKind,
    /** The event, or the member's profile. */
    val objectId: Uuid,
    /** Whose birthday it is, for a birthday. */
    val userId: Uuid?,
    /** The event's title; for a birthday the member's name. */
    val title: String,
    val allDay: Boolean,
    val startsMs: Long,
    val endsMs: Long,
    val firstDay: LocalDate,
    val lastDay: LocalDate,
    val location: String,
    val yearly: Boolean,
    /** For a yearly entry, the years since its first: the age a birthday brings. */
    val years: Int?,
    /** Whether the event is this phone's write the server has not accepted yet. */
    val pending: Boolean,
) {
    /** A birthday is the member's profile's to change, not the calendar's. */
    val isEvent: Boolean get() = kind == CalendarKind.EVENT
}

/** One date and the entries under it. */
data class DayRow(val date: LocalDate, val entries: List<CalendarRow>)

/** The event in the form: its id (none for a new one) and what the form starts with. */
data class EventEdit(val id: Uuid?, val form: EventForm)

private fun row(entry: CalendarEntry, held: Held): CalendarRow = CalendarRow(
    entry.key, entry.kind, entry.objectId, entry.userId, entry.title, entry.allDay, entry.startsMs, entry.endsMs,
    LocalDate.parse(entry.firstDay), LocalDate.parse(entry.lastDay), entry.location, entry.yearly, entry.years?.toInt(),
    held[entry.objectId]?.pending ?: false,
)

/** The instants a range of local days begins and ends at, as the core asks for them beside the days. */
private fun instants(first: LocalDate, last: LocalDate, zone: ZoneId): Pair<Long, Long> =
    first.atStartOfDay(zone).toInstant().toEpochMilli() to last.plusDays(1).atStartOfDay(zone).toInstant().toEpochMilli()

/**
 * The group's calendar for [month] as the core answers it: events,
 * yearly occurrences and member birthdays, each under the day it starts
 * on (an entry that began before the month, under the month's first day).
 */
internal suspend fun AppModel.calendarDays(groupId: Uuid, month: YearMonth, held: Held): List<DayRow> {
    val (first, last) = month.atDay(1) to month.atEndOfMonth()
    val (fromMs, toMs) = instants(first, last, zone)
    return core.calendar(groupId, first.toString(), last.toString(), fromMs, toMs)
        .map { row(it, held) }
        .groupBy { maxOf(it.firstDay, first) }
        .toSortedMap()
        .map { (date, entries) -> DayRow(date, entries) }
}

/** The month the phone is in now. */
internal fun AppModel.thisMonth(): YearMonth = YearMonth.from(Instant.ofEpochMilli(now()).atZone(zone))

/** Shows another month of the calendar. */
suspend fun AppModel.showMonth(month: YearMonth) = quiet {
    inGroup { it.copy(month = month) }
    reloadGroup()
}

/**
 * What the event form holds, in the phone's zone. An all-day event names
 * days: only the dates of [start] and [end] count, the last day included.
 */
data class EventForm(
    val title: String,
    val start: LocalDateTime,
    val end: LocalDateTime,
    val allDay: Boolean = false,
    val location: String = "",
    val yearly: Boolean = false,
    /** Where it is, as coordinates, when someone typed them; there is no map to pick it on yet. */
    val latitude: String = "",
    val longitude: String = "",
) {
    /** Why this form is not saved, if it is not: said in the form, before anything is written. */
    val problem: String?
        get() = when {
            title.isBlank() -> "The event needs a title."
            allDay && end.toLocalDate() < start.toLocalDate() -> ENDS_BEFORE_START
            !allDay && end < start -> ENDS_BEFORE_START
            else -> positionProblem(latitude, longitude)
        }

    companion object {
        const val ENDS_BEFORE_START = "The event ends before it starts."
    }
}

/** A position as two typed numbers: both or neither, and on the map. Null when it is fine. */
internal fun positionProblem(latitude: String, longitude: String): String? {
    if (latitude.isBlank() && longitude.isBlank()) return null
    val lat = latitude.trim().replace(',', '.').toDoubleOrNull()
    val lng = longitude.trim().replace(',', '.').toDoubleOrNull()
    return if (lat == null || lng == null || lat !in -90.0..90.0 || lng !in -180.0..180.0) {
        "A position is a latitude between -90 and 90 and a longitude between -180 and 180."
    } else {
        null
    }
}

/** The position two typed numbers name, when they name one. */
internal fun position(latitude: String, longitude: String): Geo? {
    val lat = latitude.trim().replace(',', '.').toDoubleOrNull() ?: return null
    val lng = longitude.trim().replace(',', '.').toDoubleOrNull() ?: return null
    return Geo(lat, lng)
}

/** The form for a new event: the next full hour, for an hour. */
fun AppModel.newEventForm(): EventForm {
    val start = Instant.ofEpochMilli(now()).atZone(zone).toLocalDateTime().truncatedTo(ChronoUnit.HOURS).plusHours(1)
    return EventForm("", start, start.plusHours(1))
}

/** The form an event is edited in: what the event itself holds, whichever of its occurrences was tapped. */
internal fun eventForm(event: Event, zone: ZoneId): EventForm {
    fun at(ms: Long, zone: ZoneId) = Instant.ofEpochMilli(ms).atZone(zone).toLocalDateTime()
    val (latitude, longitude) = event.geo?.let { it.lat.toString() to it.lng.toString() } ?: ("" to "")
    return if (event.allDay) {
        // Stored from the first day's midnight to the midnight after the last day, in UTC (07-shells.md, "Days").
        val start = at(event.starts, ZoneOffset.UTC)
        val last = at(event.ends, ZoneOffset.UTC).toLocalDate().minusDays(1).coerceAtLeast(start.toLocalDate())
        EventForm(event.title, start, last.atStartOfDay(), true, event.location, event.yearly, latitude, longitude)
    } else {
        EventForm(event.title, at(event.starts, zone), at(event.ends, zone), false, event.location, event.yearly, latitude, longitude)
    }
}

/** Opens the form on a new event. */
fun AppModel.newEvent() = inGroup { it.copy(editingEvent = EventEdit(null, newEventForm())) }

/** Opens the form on an event, read from the object: a yearly one's every occurrence leads to the one event. */
suspend fun AppModel.openEvent(id: Uuid) = quiet {
    val g = mutable.value.group?.id ?: return@quiet
    val event = (core.readObject(g, id)?.body as? ObjectBody.Event)?.v1 ?: return@quiet
    inGroup { it.copy(editingEvent = EventEdit(id, eventForm(event, zone))) }
}

/** Closes the form without saving. */
fun AppModel.closeEvent() = inGroup { it.copy(editingEvent = null) }

/** Shows the month an event starts in: where a line of the timeline about it leads. */
internal suspend fun AppModel.showEvent(id: Uuid) {
    val g = mutable.value.group?.id ?: return
    val event = (core.readObject(g, id)?.body as? ObjectBody.Event)?.v1 ?: return
    showMonth(YearMonth.from(Instant.ofEpochMilli(event.starts).atZone(if (event.allDay) ZoneOffset.UTC else zone)))
}

/**
 * Saves the form as a new event, or over [id]. A form whose end is before
 * its start is refused here, before anything is written. The calendar
 * goes to the month the event starts in, so what was saved is in view.
 */
suspend fun AppModel.saveEvent(id: Uuid?, form: EventForm) = write { g ->
    form.problem?.let { throw Refusal(it) }
    val (starts, ends) = if (form.allDay) {
        form.start.toLocalDate().atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli() to
            form.end.toLocalDate().plusDays(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    } else {
        form.start.atZone(zone).toInstant().toEpochMilli() to form.end.atZone(zone).toInstant().toEpochMilli()
    }
    val event = ObjectBody.Event(Event(form.title.trim(), starts, ends, form.allDay, form.location.trim(), position(form.latitude, form.longitude), form.yearly))
    if (id == null) core.createObject(g, null, event) else core.editObject(g, id, event)
    inGroup { it.copy(editingEvent = null, month = if (form.yearly) it.month else YearMonth.from(form.start)) }
}

suspend fun AppModel.deleteEvent(id: Uuid) = write { g ->
    core.deleteObject(g, id)
    inGroup { it.copy(editingEvent = null) }
}

// ---- The mirror into the phone's calendar ----

/** One entry as it is written into the phone's own calendar. */
data class MirrorEntry(
    /** The core's key of the entry: what the copy is found again by. */
    val key: String,
    val title: String,
    val allDay: Boolean,
    /** For an all-day entry midnight UTC of its first day, and of the day after its last. */
    val startsMs: Long,
    val endsMs: Long,
    val location: String,
)

/**
 * The phone's own calendar, as far as the mirror needs it: one calendar
 * per group, entries found by their key. The calendar provider on a phone
 * (calendar/ProviderCalendar.kt), memory in a test.
 */
interface PhoneCalendar {
    /** What is mirrored for the group now, by key. */
    fun entries(groupId: Uuid): Map<String, MirrorEntry>

    /** Writes an entry into the group's calendar, over its earlier copy if there is one; the calendar is made, or renamed, as [groupName]. */
    fun write(groupId: Uuid, groupName: String, entry: MirrorEntry)

    fun remove(groupId: Uuid, key: String)

    /** Takes the group's calendar away with everything in it. */
    fun drop(groupId: Uuid)
}

/** How far back and ahead of today the mirror reaches: the phone's calendar holds occurrences, and a yearly one has no end. */
const val MIRROR_DAYS_BACK = 31L
const val MIRROR_DAYS_AHEAD = 366L

internal const val MIRROR_PREFIX = "calendar_mirror/"

internal fun mirrorKey(groupId: Uuid) = MIRROR_PREFIX + groupId

/** Whether the group is mirrored into this phone's calendar. */
internal fun AppModel.mirrored(groupId: Uuid): Boolean = phoneCalendar != null && preferences.get(mirrorKey(groupId)) == "on"

/**
 * Turns the open group's mirror into this phone's calendar on or off. On:
 * its entries are written at once and kept in step after every sync. Off:
 * the group's calendar is taken off the phone.
 */
suspend fun AppModel.setCalendarMirror(on: Boolean) = act {
    val calendar = phoneCalendar ?: return@act
    val group = mutable.value.group ?: return@act
    preferences.set(mirrorKey(group.id), if (on) "on" else null)
    inGroup { it.copy(mirror = on) }
    if (on) mirror(group.id, group.name) else calendar.drop(group.id)
}

/** Brings the phone's calendar in step with every mirrored group: after a sync, what was added is written and what left is removed. */
internal suspend fun AppModel.mirrorCalendars() {
    for (group in mutable.value.groups) {
        if (group.view.holdsKeys && mirrored(group.view.id)) mirror(group.view.id, group.name)
    }
}

/** Takes a group's calendar off the phone: it was left, forgotten or deleted. */
internal fun AppModel.unmirror(groupId: Uuid) {
    if (preferences.get(mirrorKey(groupId)) == null) return
    preferences.set(mirrorKey(groupId), null)
    try {
        phoneCalendar?.drop(groupId)
    } catch (_: SecurityException) {
        // The permission is gone, and with it this app's way to its own calendars.
    }
}

private suspend fun AppModel.mirror(groupId: Uuid, groupName: String?) {
    val calendar = phoneCalendar ?: return
    val today = Instant.ofEpochMilli(now()).atZone(zone).toLocalDate()
    val (first, last) = today.minusDays(MIRROR_DAYS_BACK) to today.plusDays(MIRROR_DAYS_AHEAD)
    val (fromMs, toMs) = instants(first, last, zone)
    val wanted = core.calendar(groupId, first.toString(), last.toString(), fromMs, toMs).associate { entry ->
        // The phone's calendar counts an all-day entry as the core's days do: from the first day's midnight UTC to the midnight after the last.
        val (starts, ends) = if (entry.allDay) dayMs(LocalDate.parse(entry.firstDay)) to dayMs(LocalDate.parse(entry.lastDay).plusDays(1)) else entry.startsMs to entry.endsMs
        val title = when (entry.kind) {
            CalendarKind.EVENT -> entry.title
            CalendarKind.BIRTHDAY -> "${entry.title.ifBlank { "A member" }}'s birthday" + entry.years?.takeIf { it > 0u }?.let { " ($it)" }.orEmpty()
        }
        entry.key to MirrorEntry(entry.key, title, entry.allDay, starts, ends, entry.location)
    }
    try {
        val there = calendar.entries(groupId)
        for ((key, entry) in wanted) if (there[key] != entry) calendar.write(groupId, groupName ?: "deappje", entry)
        for (key in there.keys - wanted.keys) calendar.remove(groupId, key)
    } catch (_: SecurityException) {
        // The person took the calendar permission away: the mirror is off until they turn it on again.
        preferences.set(mirrorKey(groupId), null)
        inGroup { if (it.id == groupId) it.copy(mirror = false) else it }
        notice("This phone no longer lets the app write its calendar, so the mirror is off.")
    }
}
