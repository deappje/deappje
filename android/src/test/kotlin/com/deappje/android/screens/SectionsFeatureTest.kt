package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.newGroup
import com.deappje.android.syncAll
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.showMonth
import com.deappje.android.model.showSection
import java.time.LocalDate
import java.time.YearMonth
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.Album
import uniffi.deappje_core.Event
import uniffi.deappje_core.ExpensePool
import uniffi.deappje_core.Message
import uniffi.deappje_core.Note
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Poll
import uniffi.deappje_core.PollKind
import uniffi.deappje_core.PollOption
import uniffi.deappje_core.Post
import uniffi.deappje_core.TodoItem
import uniffi.deappje_core.TodoList
import uniffi.deappje_core.Venue
import uniffi.deappje_core.VenueCategory

/** Feature suite, "Screens": the group's screen and its sections (docs/01-deappje/07-shells.md, "Screen map"). */
class SectionsFeatureTest : HostCoreTest() {
    private val world = World(18)
    private val day = 24L * 60 * 60 * 1000

    @Test
    fun `F65 sections - a group's screen offers its sections in the fixed order and each opens its list`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)

        val appA = app(a)
        appA.open(Screen.Group(g))
        fun group() = appA.state.value.group!!
        // The sections, in the order of the screen map; the group opens on its timeline.
        assertEquals(listOf("Timeline", "Chat", "Photos", "Lists", "Notes", "Calendar", "Polls", "Money", "Map"), Section.entries.map { it.title })
        assertEquals("Us", group().name)
        assertEquals("admin", group().role)
        assertEquals(Section.Timeline, group().section)
        for (section in Section.entries) {
            appA.showSection(section)
            assertEquals(section, group().section)
        }
        // A new group: every list is empty, and Money has the general pool before anyone needed it.
        assertTrue(group().timeline.isEmpty() && group().chat.isEmpty() && group().albums.isEmpty() && group().lists.isEmpty())
        assertTrue(group().notes.isEmpty() && group().days.isEmpty() && group().polls.isEmpty() && group().places.isEmpty())
        assertEquals(listOf("General"), group().pools.map { it.title })
        assertTrue(group().pools[0].general)
        assertFalse(group().pools[0].created)
        assertEquals(a.core.generalPoolId(g), group().pools[0].id)

        // B writes one of everything; after A's sync each section opens its list.
        b.core.createObject(g, null, ObjectBody.Post(Post("a post")))
        b.core.createObject(g, null, ObjectBody.Message(Message("a message", null)))
        b.core.createObject(g, null, ObjectBody.Album(Album("Summer", null)))
        val list = b.core.createObject(g, null, ObjectBody.TodoList(TodoList("Shopping")))
        b.core.createObject(g, list, ObjectBody.TodoItem(TodoItem("eggs", false, null, null, 2.0)))
        b.core.createObject(g, list, ObjectBody.TodoItem(TodoItem("milk", false, null, null, 1.0)))
        b.core.createObject(g, null, ObjectBody.Note(Note("Plan")))
        b.core.createObject(g, null, ObjectBody.Event(Event("Dinner", 10 * day + 19 * 3_600_000, 10 * day + 21 * 3_600_000, false, "The Pub", null, false)))
        b.core.createObject(g, null, ObjectBody.Poll(Poll("Where?", PollKind.CHOICE, listOf(PollOption("10000000-0000-4000-8000-0000000000f1", "Pub", null, 1.0)), false, null)))
        b.core.createObject(g, null, ObjectBody.ExpensePool(ExpensePool("Ski trip", false)))
        b.core.createObject(g, null, ObjectBody.Venue(Venue("The Pub", VenueCategory.PUB, "", null, "", "")))
        syncAll(b)
        appA.refresh()

        appA.showSection(Section.Timeline)
        assertEquals(listOf("a post"), group().posts.map { it.text })
        appA.showSection(Section.Chat)
        assertEquals(listOf("a message"), group().chat.map { it.text })
        appA.showSection(Section.Photos)
        assertEquals(listOf("Summer"), group().albums.map { it.title })
        appA.showSection(Section.Lists)
        assertEquals(listOf("Shopping"), group().lists.map { it.title })
        assertEquals(listOf("milk", "eggs"), group().lists[0].items.map { it.text })
        appA.showSection(Section.Notes)
        assertEquals(listOf("Plan"), group().notes.map { it.title })
        appA.showSection(Section.Calendar)
        appA.showMonth(YearMonth.of(1970, 1))
        assertEquals(listOf(LocalDate.ofEpochDay(10)), group().days.map { it.date })
        assertEquals(listOf("Dinner"), group().days[0].entries.map { it.title })
        appA.showSection(Section.Polls)
        assertEquals(listOf("Where?"), group().polls.map { it.question })
        appA.showSection(Section.Money)
        assertEquals(listOf("General", "Ski trip"), group().pools.map { it.title })
        appA.showSection(Section.Map)
        assertEquals(listOf(VenueCategory.PUB), group().places.map { it.category })
        assertEquals(listOf("The Pub"), group().places[0].venues.map { it.name })
        assertEquals(Section.Map, group().section)

        // Leaving the group's screen and coming back opens on the timeline again.
        appA.open(Screen.Groups)
        assertEquals(null, appA.state.value.group)
        appA.open(Screen.Group(g))
        assertEquals(Section.Timeline, group().section)
        assertEquals(listOf("a post"), group().posts.map { it.text })
    }
}
