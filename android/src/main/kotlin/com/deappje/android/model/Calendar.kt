package com.deappje.android.model

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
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
