package com.deappje.android.model

import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit
import uniffi.deappje_core.Event
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/** A calendar event. */
data class EventRow(
    val id: Uuid,
    val title: String,
    val startsMs: Long,
    val endsMs: Long,
    val allDay: Boolean,
    val location: String,
    val yearly: Boolean,
    val pending: Boolean,
)

/** One date and the events that start on it. */
data class DayRow(val date: LocalDate, val events: List<EventRow>)

/**
 * The date an event starts on: an all-day event names a day, whatever the
 * phone's zone; any other is read in the phone's zone.
 */
internal fun startDate(startsMs: Long, allDay: Boolean, zone: ZoneId): LocalDate =
    Instant.ofEpochMilli(startsMs).atZone(if (allDay) ZoneOffset.UTC else zone).toLocalDate()

/**
 * The group's events by date, each under the day it starts on. Member
 * birthdays and a yearly event's later years are the core's calendar
 * derivation and come with it (docs/01-deappje/07-shells.md, "Order").
 */
internal fun days(held: Held, zone: ZoneId): List<DayRow> = held.objects
    .mapNotNull { o ->
        (o.body as? ObjectBody.Event)?.v1?.let { EventRow(o.id, it.title, it.starts, it.ends, it.allDay, it.location, it.yearly, o.pending) }
    }
    .sortedWith(compareBy({ it.startsMs }, { it.id }))
    .groupBy { startDate(it.startsMs, it.allDay, zone) }
    .toSortedMap()
    .map { (date, events) -> DayRow(date, events) }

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
) {
    /** Why this form is not saved, if it is not: said in the form, before anything is written. */
    val problem: String?
        get() = when {
            title.isBlank() -> "The event needs a title."
            allDay && end.toLocalDate() < start.toLocalDate() -> ENDS_BEFORE_START
            !allDay && end < start -> ENDS_BEFORE_START
            else -> null
        }

    companion object {
        const val ENDS_BEFORE_START = "The event ends before it starts."
    }
}

/** The form for a new event: the next full hour, for an hour. */
fun AppModel.newEventForm(): EventForm {
    val start = Instant.ofEpochMilli(now()).atZone(zone).toLocalDateTime().truncatedTo(ChronoUnit.HOURS).plusHours(1)
    return EventForm("", start, start.plusHours(1))
}

/** The form an event is edited in. */
fun AppModel.eventForm(event: EventRow): EventForm {
    fun at(ms: Long, zone: ZoneId) = Instant.ofEpochMilli(ms).atZone(zone).toLocalDateTime()
    return if (event.allDay) {
        // Stored from the first day's midnight to the midnight after the last day, in UTC.
        val start = at(event.startsMs, ZoneOffset.UTC)
        val last = at(event.endsMs, ZoneOffset.UTC).toLocalDate().minusDays(1).coerceAtLeast(start.toLocalDate())
        EventForm(event.title, start, last.atStartOfDay(), true, event.location, event.yearly)
    } else {
        EventForm(event.title, at(event.startsMs, zone), at(event.endsMs, zone), false, event.location, event.yearly)
    }
}

/**
 * Saves the form as a new event, or over [id]. A form whose end is before
 * its start is refused here, before anything is written; what the form
 * does not show of an existing event (its position) stays.
 */
suspend fun AppModel.saveEvent(id: Uuid?, form: EventForm) = write { g ->
    form.problem?.let { throw Refusal(it) }
    val (starts, ends) = if (form.allDay) {
        form.start.toLocalDate().atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli() to
            form.end.toLocalDate().plusDays(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    } else {
        form.start.atZone(zone).toInstant().toEpochMilli() to form.end.atZone(zone).toInstant().toEpochMilli()
    }
    val geo = id?.let { (core.readObject(g, it)?.body as? ObjectBody.Event)?.v1?.geo }
    val event = ObjectBody.Event(Event(form.title.trim(), starts, ends, form.allDay, form.location.trim(), geo, form.yearly))
    if (id == null) core.createObject(g, null, event) else core.editObject(g, id, event)
}

suspend fun AppModel.deleteEvent(id: Uuid) = write { g -> core.deleteObject(g, id) }
