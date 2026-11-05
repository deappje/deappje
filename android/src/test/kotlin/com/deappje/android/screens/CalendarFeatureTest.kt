package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.body
import com.deappje.android.model.EventForm
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.deleteEvent
import com.deappje.android.model.eventForm
import com.deappje.android.model.saveEvent
import com.deappje.android.model.showSection
import com.deappje.android.newGroup
import com.deappje.android.ofType
import java.time.LocalDate
import java.time.LocalDateTime
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.Event
import uniffi.deappje_core.Geo
import uniffi.deappje_core.ObjectBody

/** Feature suite, "Screens": the calendar. The app's model reads times in UTC here. */
class CalendarFeatureTest : HostCoreTest() {
    private val world = World(22)

    private fun at(day: Int, hour: Int, minute: Int = 0) = LocalDateTime.of(2026, 12, day, hour, minute)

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
        fun days() = appA.state.value.group!!.days

        // Events by date: each under the day it starts on, the days in order, a day's events by their start.
        appA.saveEvent(null, EventForm("Dinner", at(10, 19), at(10, 21), location = " The Pub "))
        appA.saveEvent(null, EventForm("Mum's birthday", at(8, 0), at(8, 0), allDay = true, yearly = true))
        appA.saveEvent(null, EventForm("Brunch", at(10, 11), at(10, 12, 30)))
        assertNull(appA.state.value.notice)
        assertEquals(listOf(LocalDate.of(2026, 12, 8), LocalDate.of(2026, 12, 10)), days().map { it.date })
        assertEquals(listOf("Mum's birthday"), days()[0].events.map { it.title })
        assertEquals(listOf("Brunch", "Dinner"), days()[1].events.map { it.title })
        val dinner = days()[1].events[1]
        assertEquals("The Pub", dinner.location)
        assertFalse(dinner.pending)
        // An all-day event is stored from its first day's midnight to the midnight after its last, a yearly one says so.
        val birthday = body<ObjectBody.Event>(a.core.readObject(g, days()[0].events[0].id)).v1
        val midnight = LocalDate.of(2026, 12, 8).toEpochDay() * 86_400_000
        assertEquals(Event("Mum's birthday", midnight, midnight + 86_400_000, true, "", null, true), birthday)
        assertTrue(days()[0].events[0].yearly)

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
        assertEquals(days(), appB.state.value.group!!.days)

        // Edit: the form opens with what the event has; moved a day later it is under that day, on both phones.
        val form = appA.eventForm(dinner)
        assertEquals(EventForm("Dinner", at(10, 19), at(10, 21), location = "The Pub"), form)
        appA.dismissNotice()
        appA.saveEvent(dinner.id, form.copy(title = "Dinner at eight", start = at(11, 20), end = at(11, 22)))
        assertEquals(listOf(8, 10, 11), days().map { it.date.dayOfMonth })
        assertEquals(listOf("Dinner at eight"), days()[2].events.map { it.title })
        appB.refresh()
        assertEquals(days(), appB.state.value.group!!.days)
        // An edit that would end before it starts is refused the same way; the event stays as it was.
        appA.saveEvent(dinner.id, form.copy(start = at(11, 23), end = at(11, 22)))
        assertEquals("The event ends before it starts.", appA.state.value.notice)
        assertEquals(at(11, 20), appA.eventForm(days()[2].events[0]).start)
        assertTrue(a.core.listObjects(g).none { it.pending })

        // An all-day event over several days reads back as its first and last day; what the form does not show stays.
        b.core.createObject(g, null, ObjectBody.Event(Event("Ski trip", midnight + 12 * 86_400_000, midnight + 15 * 86_400_000, true, "Alps", Geo(46.0, 7.7), false)))
        b.core.sync()
        appA.refresh()
        val trip = days().last().events.single()
        assertEquals(LocalDate.of(2026, 12, 20), days().last().date)
        val tripForm = appA.eventForm(trip)
        assertEquals(LocalDate.of(2026, 12, 20) to LocalDate.of(2026, 12, 22), tripForm.start.toLocalDate() to tripForm.end.toLocalDate())
        appA.saveEvent(trip.id, tripForm.copy(location = "The Alps"))
        val saved = body<ObjectBody.Event>(a.core.readObject(g, trip.id)).v1
        assertEquals(Event("Ski trip", midnight + 12 * 86_400_000, midnight + 15 * 86_400_000, true, "The Alps", Geo(46.0, 7.7), false), saved)

        // Delete.
        appA.deleteEvent(trip.id)
        appA.deleteEvent(days()[0].events[0].id)
        assertEquals(listOf(10, 11), days().map { it.date.dayOfMonth })
        appB.refresh()
        assertEquals(days(), appB.state.value.group!!.days)
    }
}
