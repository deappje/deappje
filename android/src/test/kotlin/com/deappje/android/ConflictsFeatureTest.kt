package com.deappje.android

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.Album
import uniffi.deappje_core.DroppedEdit
import uniffi.deappje_core.Event
import uniffi.deappje_core.InvalidWrite
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Post
import uniffi.deappje_core.SyncFailure

/**
 * Feature suite, "Conflicts" (docs/01-deappje/03-testing.md): the rebase as
 * the shell sees it through the SyncReport and the rows.
 */
class ConflictsFeatureTest : HostCoreTest() {
    private val world = World(15)

    /** A and B in a group B joined. */
    private suspend fun pair(name: String): Triple<Phone, Phone, String> {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, name)
        addMember(a, b, g)
        return Triple(a, b, g)
    }

    private val base = Event("Dinner", 1000, 2000, false, "", null, false)

    private fun event(e: Event): ObjectBody = ObjectBody.Event(e)

    private fun album(title: String): ObjectBody = ObjectBody.Album(Album(title, null))

    @Test
    fun `F40 different fields`() = runBlocking {
        val (a, b, g) = pair("Fields")
        val ev = a.core.createObject(g, null, event(base))
        syncAll(a, b)
        // Offline: A retitles, B places it.
        a.core.editObject(g, ev, event(base.copy(title = "Dinner at eight")))
        b.core.editObject(g, ev, event(base.copy(location = "The Pub")))
        a.core.sync()
        val rebased = b.core.sync()
        assertTrue(rebased.invalid.isEmpty())
        assertTrue(rebased.changed.contains(g))
        a.core.sync()
        val both = base.copy(title = "Dinner at eight", location = "The Pub")
        assertEquals(both, body<ObjectBody.Event>(a.core.readObject(g, ev)).v1)
        assertEquals(both, body<ObjectBody.Event>(b.core.readObject(g, ev)).v1)
        assertFalse(b.core.readObject(g, ev)!!.pending)
    }

    @Test
    fun `F41 same field`() = runBlocking {
        // An album: any member edits it (a post is its author's alone, F20).
        val (a, b, g) = pair("Same field")
        val al = a.core.createObject(g, null, album("Summer"))
        syncAll(a, b)
        a.core.editObject(g, al, album("A's title"))
        b.core.editObject(g, al, album("B's title"))
        // A pushes first; B's push is the later one and wins the field.
        a.core.sync()
        assertEquals(album("A's title"), a.core.readObject(g, al)?.body)
        val rebased = b.core.sync()
        assertTrue(rebased.invalid.isEmpty())
        assertFalse(b.core.readObject(g, al)!!.pending)
        assertEquals(album("B's title"), b.core.readObject(g, al)?.body)
        // The loser's local view updates on its next sync.
        assertEquals(album("A's title"), a.core.readObject(g, al)?.body)
        val caught = a.core.sync()
        assertTrue(caught.changed.contains(g))
        assertEquals(album("B's title"), a.core.readObject(g, al)?.body)
    }

    @Test
    fun `F42 edit vs delete`() = runBlocking {
        // B's own post, which any member may delete.
        val (a, b, g) = pair("Edit vs delete")
        val p = post(b, g, "to go")
        syncAll(b, a)
        b.core.editObject(g, p, ObjectBody.Post(Post("to stay")))
        assertTrue(b.core.readObject(g, p)!!.pending)
        a.core.deleteObject(g, p)
        a.core.sync()
        // B's edit meets the tombstone: dropped, reported by its object.
        val report = b.core.sync()
        assertEquals(listOf(DroppedEdit(g, p)), report.editsDropped)
        assertTrue(report.changed.contains(g))
        assertTrue(report.invalid.isEmpty())
        assertEquals(emptyList<SyncFailure>(), report.failures)
        assertNull(b.core.readObject(g, p))
        assertFalse(b.core.listObjects(g).any { it.id == p })
        // Nothing of it comes back: a further sync on either side changes nothing.
        val again = b.core.sync()
        assertFalse(again.changed.contains(g))
        assertTrue(again.editsDropped.isEmpty())
        assertFalse(a.core.sync().changed.contains(g))
        assertNull(a.core.readObject(g, p))
    }

    @Test
    fun `F43 invalid rebase`() = runBlocking {
        val (a, b, g) = pair("Invalid rebase")
        val ev = a.core.createObject(g, null, event(base))
        syncAll(a, b)
        // Each edit is valid alone; together the end comes before the start.
        a.core.editObject(g, ev, event(base.copy(starts = 1500)))
        b.core.editObject(g, ev, event(base.copy(ends = 1200)))
        a.core.sync()
        val parked = b.core.sync()
        assertEquals(listOf(InvalidWrite(g, ev, "the event ends before it starts")), parked.invalid)
        assertEquals(emptyList<SyncFailure>(), parked.failures)
        // Parked: B shows the merged result as pending; a further sync pushes
        // nothing of it (the report names it once, at the rebase).
        val shown = b.core.readObject(g, ev)!!
        assertTrue(shown.pending)
        assertEquals(base.copy(starts = 1500, ends = 1200), body<ObjectBody.Event>(shown).v1)
        assertEquals(emptyList<SyncFailure>(), b.core.sync().failures)
        assertTrue(b.core.readObject(g, ev)!!.pending)
        a.core.sync()
        assertEquals(base.copy(starts = 1500), body<ObjectBody.Event>(a.core.readObject(g, ev)).v1)
        // Fixing the object clears it: the next sync pushes the fixed one.
        b.core.editObject(g, ev, event(base.copy(starts = 1500, ends = 3000)))
        val cleared = b.core.sync()
        assertTrue(cleared.invalid.isEmpty())
        assertFalse(b.core.readObject(g, ev)!!.pending)
        a.core.sync()
        assertEquals(base.copy(starts = 1500, ends = 3000), body<ObjectBody.Event>(a.core.readObject(g, ev)).v1)
        assertSame(a.core.listObjects(g), b.core.listObjects(g))
    }
}
