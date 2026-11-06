package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.Phone
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.body
import com.deappje.android.model.AppModel
import com.deappje.android.model.CalendarRow
import com.deappje.android.model.EventForm
import com.deappje.android.model.MirrorEntry
import com.deappje.android.model.PhoneCalendar
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.closeEvent
import com.deappje.android.model.deleteEvent
import com.deappje.android.model.leaveGroup
import com.deappje.android.model.newEvent
import com.deappje.android.model.openEvent
import com.deappje.android.model.saveEvent
import com.deappje.android.model.saveProfile
import com.deappje.android.model.setCalendarMirror
import com.deappje.android.model.setRole
import com.deappje.android.model.showMonth
import com.deappje.android.model.showSection
import com.deappje.android.newGroup
import com.deappje.android.ofType
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.YearMonth
import java.time.ZoneOffset
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.Birthday
import uniffi.deappje_core.CalendarKind
import uniffi.deappje_core.Event
import uniffi.deappje_core.Geo
import uniffi.deappje_core.ObjectBody

/** Feature suite, "Screens" and "Derivations": the calendar. The app's model reads times in UTC here. */
class CalendarFeatureTest : HostCoreTest() {
    private val world = World(22)
    private val december = YearMonth.of(2026, 12)

    private fun at(day: Int, hour: Int, minute: Int = 0) = LocalDateTime.of(2026, 12, day, hour, minute)

    private fun utc(date: LocalDate) = date.toEpochDay() * 86_400_000

    /** The phone's calendar of the tests: what was written, by group and key. */
    private class MemoryCalendar : PhoneCalendar {
        val names = HashMap<String, String>()
        val calendars = HashMap<String, MutableMap<String, MirrorEntry>>()
        var writes = 0

        override fun entries(groupId: String): Map<String, MirrorEntry> = calendars[groupId].orEmpty().toMap()

        override fun write(groupId: String, groupName: String, entry: MirrorEntry) {
            writes += 1
            names[groupId] = groupName
            calendars.getOrPut(groupId) { HashMap() }[entry.key] = entry
        }

        override fun remove(groupId: String, key: String) {
            calendars[groupId]?.remove(key)
        }

        override fun drop(groupId: String) {
            calendars.remove(groupId)
            names.remove(groupId)
        }
    }

    @Test
    fun `F81 calendar - events by date, a form whose end is before its start is refused before anything is written`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        appA.open(Screen.Group(g))
        appA.showSection(Section.Calendar)
        appA.showMonth(december)
        fun days() = appA.state.value.group!!.days

        // Events by date: each under the day it starts on, the days in order, a day's events by their start.
        appA.newEvent()
        assertEquals("", appA.state.value.group!!.editingEvent!!.form.title)
        appA.saveEvent(null, EventForm("Dinner", at(10, 19), at(10, 21), location = " The Pub "))
        assertNull(appA.state.value.group!!.editingEvent)
        appA.saveEvent(null, EventForm("Mum's birthday", at(8, 0), at(8, 0), allDay = true, yearly = true))
        appA.saveEvent(null, EventForm("Brunch", at(10, 11), at(10, 12, 30)))
        assertNull(appA.state.value.notice)
        assertEquals(listOf(LocalDate.of(2026, 12, 8), LocalDate.of(2026, 12, 10)), days().map { it.date })
        assertEquals(listOf("Mum's birthday"), days()[0].entries.map { it.title })
        assertEquals(listOf("Brunch", "Dinner"), days()[1].entries.map { it.title })
        val dinner = days()[1].entries[1]
        assertEquals("The Pub", dinner.location)
        assertFalse(dinner.pending)
        // An all-day event is stored from its first day's midnight to the midnight after its last (07-shells.md, "Days").
        val birthday = body<ObjectBody.Event>(a.core.readObject(g, days()[0].entries[0].objectId)).v1
        val midnight = utc(LocalDate.of(2026, 12, 8))
        assertEquals(Event("Mum's birthday", midnight, midnight + 86_400_000, true, "", null, true), birthday)
        assertTrue(days()[0].entries[0].yearly)

        // A form whose end is before its start says so and is refused: nothing is written, nothing waits in the outbox.
        val crossed = EventForm("Backwards", at(12, 20), at(12, 19))
        assertEquals("The event ends before it starts.", crossed.problem)
        appA.saveEvent(null, crossed)
        assertEquals("The event ends before it starts.", appA.state.value.notice)
        assertEquals(3, ofType<ObjectBody.Event>(a, g).size)
        assertTrue(a.core.listObjects(g).none { it.pending })
        assertEquals(listOf("The event needs a title.", "The event ends before it starts.", null), listOf(
            EventForm(" ", at(12, 19), at(12, 20)).problem,
            EventForm("Trip", at(14, 0), at(13, 0), allDay = true).problem,
            EventForm("Instant", at(12, 19), at(12, 19)).problem,
        ))

        // The other phone sees the same days.
        val appB = app(b)
        appB.open(Screen.Group(g))
        appB.showSection(Section.Calendar)
        appB.showMonth(december)
        assertEquals(days(), appB.state.value.group!!.days)

        // Edit: the form opens with what the event has; moved a day later it is under that day, on both phones.
        appA.openEvent(dinner.objectId)
        val form = appA.state.value.group!!.editingEvent!!.form
        assertEquals(EventForm("Dinner", at(10, 19), at(10, 21), location = "The Pub"), form)
        appA.dismissNotice()
        appA.saveEvent(dinner.objectId, form.copy(title = "Dinner at eight", start = at(11, 20), end = at(11, 22)))
        assertEquals(listOf(8, 10, 11), days().map { it.date.dayOfMonth })
        assertEquals(listOf("Dinner at eight"), days()[2].entries.map { it.title })
        appB.refresh()
        assertEquals(days(), appB.state.value.group!!.days)
        // An edit that would end before it starts is refused the same way; the event stays as it was.
        appA.saveEvent(dinner.objectId, form.copy(start = at(11, 23), end = at(11, 22)))
        assertEquals("The event ends before it starts.", appA.state.value.notice)
        assertEquals(at(11, 20).toEpochSecond(ZoneOffset.UTC) * 1000, days()[2].entries[0].startsMs)
        assertTrue(a.core.listObjects(g).none { it.pending })
        appA.closeEvent()

        // An all-day event over several days reads back as its first and last day; its position stays through an edit.
        val trip = LocalDate.of(2026, 12, 20)
        b.core.createObject(g, null, ObjectBody.Event(Event("Ski trip", utc(trip), utc(trip.plusDays(3)), true, "Alps", Geo(46.0, 7.7), false)))
        b.core.sync()
        appA.refresh()
        val shown = days().last().entries.single()
        assertEquals(trip to trip.plusDays(2), shown.firstDay to shown.lastDay)
        appA.openEvent(shown.objectId)
        val tripForm = appA.state.value.group!!.editingEvent!!.form
        assertEquals(trip to trip.plusDays(2), tripForm.start.toLocalDate() to tripForm.end.toLocalDate())
        appA.saveEvent(shown.objectId, tripForm.copy(location = "The Alps"))
        assertEquals(Event("Ski trip", utc(trip), utc(trip.plusDays(3)), true, "The Alps", Geo(46.0, 7.7), false), body<ObjectBody.Event>(a.core.readObject(g, shown.objectId)).v1)

        // Delete.
        appA.deleteEvent(shown.objectId)
        appA.deleteEvent(days()[0].entries[0].objectId)
        assertEquals(listOf(10, 11), days().map { it.date.dayOfMonth })
        appB.refresh()
        assertEquals(days(), appB.state.value.group!!.days)
    }

    @Test
    fun `F71 calendar - the month as the core derives it, with birthdays and a yearly event in every year`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        val november = YearMonth.of(2026, 11)
        for (app in listOf(appA, appB)) {
            app.open(Screen.Group(g))
            app.showSection(Section.Calendar)
            app.showMonth(november)
        }
        fun rows(app: AppModel) = app.state.value.group!!.days.flatMap { it.entries }
        fun nov(day: Int, hour: Int = 0) = LocalDateTime.of(2026, 11, day, hour, 0)

        // A timed event, an all-day one over four days, a yearly all-day one from 1950, and two birthdays.
        appA.saveEvent(null, EventForm("Dinner", nov(5, 18), nov(5, 21), location = "The Pub"))
        appA.saveEvent(null, EventForm("Cabin", nov(20), nov(23), allDay = true))
        appA.saveEvent(null, EventForm("Oma", LocalDateTime.of(1950, 11, 30, 0, 0), LocalDateTime.of(1950, 11, 30, 0, 0), allDay = true, yearly = true))
        appA.saveProfile("Anna", Birthday(11u, 5u, 1990u))
        appB.saveProfile("Bob", Birthday(2u, 29u, null))
        appA.showMonth(november)
        appA.refresh()
        appB.refresh()

        // The rows are what the core answers for the month, in its order, the same on both phones.
        val (first, last) = november.atDay(1) to november.atEndOfMonth()
        val entries = a.core.calendar(g, first.toString(), last.toString(), utc(first), utc(last.plusDays(1)))
        assertEquals(entries.map { it.key }, rows(appA).map { it.key })
        assertEquals(rows(appA), rows(appB))
        assertEquals(listOf("Anna", "Dinner", "Cabin", "Oma"), rows(appA).map { it.title })
        // The birthday: the member's, with the age it brings, keyed per year.
        val birthday = rows(appA)[0]
        assertEquals(listOf(CalendarKind.BIRTHDAY, a.userId, 36, true), listOf(birthday.kind, birthday.userId, birthday.years, birthday.allDay))
        assertEquals("${a.core.memberProfileId(g, a.userId)}@2026", birthday.key)
        assertFalse(birthday.isEvent)
        // The event with its instants, the all-day one with its days, the yearly one in its 76th year.
        fun row(title: String): CalendarRow = rows(appA).first { it.title == title }
        assertEquals(nov(5, 18).toEpochSecond(ZoneOffset.UTC) * 1000, row("Dinner").startsMs)
        assertEquals(LocalDate.of(2026, 11, 20) to LocalDate.of(2026, 11, 23), row("Cabin").firstDay to row("Cabin").lastDay)
        assertEquals(listOf(76, true, LocalDate.of(2026, 11, 30)), listOf(row("Oma").years, row("Oma").yearly, row("Oma").firstDay))
        // Under the day each starts on.
        assertEquals(listOf(5, 20, 30), appA.state.value.group!!.days.map { it.date.dayOfMonth })

        // The 29 February falls on the 28th in 2027 and on the 29th in 2028.
        appA.showMonth(YearMonth.of(2027, 2))
        assertEquals(listOf("Bob" to LocalDate.of(2027, 2, 28)), rows(appA).map { it.title to it.firstDay })
        appA.showMonth(YearMonth.of(2028, 2))
        assertEquals(listOf("Bob" to LocalDate.of(2028, 2, 29)), rows(appA).map { it.title to it.firstDay })
        // The yearly event is there every year; a month with nothing is empty.
        appA.showMonth(YearMonth.of(2031, 11))
        assertEquals(listOf("Anna" to 41, "Oma" to 81), rows(appA).map { it.title to it.years })
        appA.showMonth(YearMonth.of(2026, 10))
        assertTrue(rows(appA).isEmpty())

        // Any occurrence of a yearly event opens the one event; an edit moves the entry on the other phone, a delete takes it away.
        appA.showMonth(november)
        appA.openEvent(row("Oma").objectId)
        assertEquals(LocalDate.of(1950, 11, 30), appA.state.value.group!!.editingEvent!!.form.start.toLocalDate())
        appA.closeEvent()
        appA.openEvent(row("Dinner").objectId)
        appA.saveEvent(row("Dinner").objectId, appA.state.value.group!!.editingEvent!!.form.copy(start = nov(7, 18), end = nov(7, 21)))
        appB.refresh()
        assertEquals(LocalDate.of(2026, 11, 7), rows(appB).first { it.title == "Dinner" }.firstDay)
        appA.deleteEvent(row("Cabin").objectId)
        appB.refresh()
        assertEquals(listOf("Anna", "Dinner", "Oma"), rows(appB).map { it.title })
    }

    @Test
    fun `F89 calendar mirror - the derived calendar written to the phone's calendar by key, what left it removed`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Family")
        addMember(a, b, g)
        // This phone's clock says 10 November 2026: the mirror reaches a month back and a year ahead of it.
        val today = LocalDate.of(2026, 11, 10)
        val calendar = MemoryCalendar()
        val appA = AppModel(a.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, phoneCalendar = calendar, now = { utc(today) + 12 * 3_600_000 }).also { it.start() }
        val appB = app(b)
        for (app in listOf(appA, appB)) {
            app.open(Screen.Group(g))
            app.showSection(Section.Calendar)
        }
        fun nov(day: Int, hour: Int = 0) = LocalDateTime.of(2026, 11, day, hour, 0)
        appA.saveEvent(null, EventForm("Dinner", nov(12, 18), nov(12, 21), location = "The Pub"))
        appA.saveEvent(null, EventForm("Cabin", nov(20), nov(22), allDay = true))
        appA.saveEvent(null, EventForm("Long ago", LocalDateTime.of(2020, 1, 1, 9, 0), LocalDateTime.of(2020, 1, 1, 10, 0)))
        appA.saveProfile("Anna", Birthday(11u, 30u, 1990u))
        appB.refresh()

        // Off until the person turns it on; a phone without a calendar is not offered it.
        assertTrue(appA.state.value.canMirror)
        assertFalse(appB.state.value.canMirror)
        assertFalse(appA.state.value.group!!.mirror)
        assertTrue(calendar.calendars.isEmpty())

        // On: one calendar for the group, the core's entries in reach written under the core's keys.
        appA.setCalendarMirror(true)
        assertTrue(appA.state.value.group!!.mirror)
        assertEquals(mapOf(g to "Family"), calendar.names)
        val mirrored = calendar.calendars.getValue(g)
        val core = a.core.calendar(g, "2026-10-10", "2027-11-11", utc(LocalDate.of(2026, 10, 10)), utc(LocalDate.of(2027, 11, 12)))
        assertEquals(core.map { it.key }.toSet(), mirrored.keys)
        assertEquals(setOf("Dinner", "Cabin", "Anna's birthday (36)"), mirrored.values.map { it.title }.toSet())
        val dinner = mirrored.values.first { it.title == "Dinner" }
        assertEquals(listOf(false, nov(12, 18).toEpochSecond(ZoneOffset.UTC) * 1000, nov(12, 21).toEpochSecond(ZoneOffset.UTC) * 1000, "The Pub"), listOf(dinner.allDay, dinner.startsMs, dinner.endsMs, dinner.location))
        // An all-day entry is days: from its first day's midnight UTC to the midnight after its last.
        val cabin = mirrored.values.first { it.title == "Cabin" }
        assertEquals(listOf(true, utc(LocalDate.of(2026, 11, 20)), utc(LocalDate.of(2026, 11, 23))), listOf(cabin.allDay, cabin.startsMs, cabin.endsMs))

        // A sync that changes nothing writes nothing.
        val writes = calendar.writes
        appA.refresh()
        assertEquals(writes, calendar.writes)

        // What another phone changes arrives with the sync: the entry under the same key is rewritten, and only it.
        appB.showMonth(YearMonth.of(2026, 11))
        val theirs = appB.state.value.group!!.days.flatMap { it.entries }.first { it.title == "Dinner" }
        appB.openEvent(theirs.objectId)
        appB.saveEvent(theirs.objectId, appB.state.value.group!!.editingEvent!!.form.copy(title = "Dinner at eight", start = nov(12, 20), end = nov(12, 23)))
        appA.refresh()
        assertEquals(writes + 1, calendar.writes)
        assertEquals("Dinner at eight", calendar.calendars.getValue(g).getValue(dinner.key).title)
        assertEquals(nov(12, 20).toEpochSecond(ZoneOffset.UTC) * 1000, calendar.calendars.getValue(g).getValue(dinner.key).startsMs)

        // What left the calendar is removed from the phone's.
        appB.deleteEvent(appB.state.value.group!!.days.flatMap { it.entries }.first { it.title == "Cabin" }.objectId)
        appA.refresh()
        assertFalse(calendar.calendars.getValue(g).containsKey(cabin.key))
        assertEquals(2, calendar.calendars.getValue(g).size)

        // Off: the group's calendar is taken off the phone. On again and then leaving the group: gone as well.
        appA.setCalendarMirror(false)
        assertFalse(appA.state.value.group!!.mirror)
        assertTrue(calendar.calendars.isEmpty())
        appA.setCalendarMirror(true)
        assertEquals(2, calendar.calendars.getValue(g).size)
        appA.setRole(userB, "admin")
        appA.leaveGroup()
        assertTrue(calendar.calendars.isEmpty())
    }
}
