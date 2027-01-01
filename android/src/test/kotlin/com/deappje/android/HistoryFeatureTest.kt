package com.deappje.android

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.GroupView
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Post
import uniffi.deappje_core.SyncFailure

/**
 * Feature suite, "A second device, history and the window"
 * (docs/01-deappje/03-testing.md). `advance` moves the relay's clock,
 * `sweep` runs its eviction and request expiry (core/AGENTS.md).
 */
class HistoryFeatureTest : HostCoreTest() {
    private val world = World(13)

    private suspend fun phase(p: Phone, g: String): String? = p.core.listGroups().firstOrNull { it.id == g }?.phase

    private suspend fun texts(p: Phone, g: String): List<String> = ofType<ObjectBody.Post>(p, g).map { (it.body as ObjectBody.Post).v1.text }

    private suspend fun withoutSecrets(p: Phone, g: String) = p.core.listObjects(g).filter { it.body !is ObjectBody.InviteSecret }

    @Test
    fun `F13 own device`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Mine")
        post(a, g, "one")
        post(a, g, "two")
        a.core.sync()

        // A2 signs in as A's user, registers, syncs: it asks for the keys.
        val a2 = world.phone(userA)
        val asked = a2.core.sync()
        assertEquals(emptyList<String>(), asked.keysReceived)
        assertEquals(emptyList<SyncFailure>(), asked.failures)
        assertEquals(GroupView(g, null, false, "new", "admin"), a2.core.listGroups().first { it.id == g })
        assertTrue(a2.core.listObjects(g).isEmpty())

        val pending = a.core.pendingKeyRequests().filter { it.groupId == g }
        assertEquals(1, pending.size)
        assertEquals(userA, pending[0].userId)
        assertEquals("android", pending[0].platform)
        assertEquals(a2.core.deviceId(), pending[0].deviceId)
        assertEquals(a2.core.fingerprint(), pending[0].fingerprint)
        // No invite vouches for a device of one's own: the field is absent,
        // and there is nothing a tap could seal its keys under. Its pairing
        // code carries what is.
        assertNull(pending[0].inviteVerified)
        assertTrue(pending[0].needsPairing)
        assertEquals(1, a.core.approvePairing(a2.core.pairingCode()).size)

        val report = a2.core.sync()
        assertEquals(listOf(g), report.keysReceived)
        assertTrue(report.changed.contains(g))
        assertEquals("holder", phase(a2, g))
        assertSame(a.core.listObjects(g), a2.core.listObjects(g))
        assertEquals(texts(a, g), texts(a2, g))
    }

    @Test
    fun `F14 catch-up after eviction`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val a2 = world.phone(userA)
        val g = newGroup(a, "Old timers")
        addOwnDevice(a, a2, g)
        val posts = listOf("first", "second", "third").map { post(a, g, it) }
        syncAll(a, a2)
        val held = a.core.listObjects(g)
        assertEquals(4, held.size)

        // Every device acked, the window passes and the sweep empties the server.
        world.windowPasses()

        // B joins: the key comes, and the window holds only the invite secret
        // A pushed after the sweep; the rest is a holder's to give.
        val b = world.phone(userB)
        addMember(a, b, g)
        assertEquals("catching_up", phase(b, g))
        assertTrue(b.core.listObjects(g).all { it.body is ObjectBody.InviteSecret })
        assertEquals(1, b.core.listObjects(g).size)
        val waiting = b.core.sync()
        assertEquals(emptyList<SyncFailure>(), waiting.failures)
        assertEquals("catching_up", phase(b, g))

        // A syncs: it serves the history; B's next sync makes it a holder.
        val served = a.core.sync()
        assertEquals(emptyList<SyncFailure>(), served.failures)
        val done = b.core.sync()
        assertTrue(done.changed.contains(g))
        assertEquals(emptyList<String>(), done.startedOver)
        assertEquals(emptyList<SyncFailure>(), done.failures)
        assertEquals("holder", phase(b, g))
        val seen = b.core.listObjects(g)
        for (p in posts) {
            val o = seen.first { it.id == p }
            assertEquals(userA, o.author)
            assertFalse(o.pending)
        }
        assertSame(held, withoutSecrets(b, g))
    }

    @Test
    fun `F15 no wake-up`() = runBlocking {
        // No `historyReady` call at all: the catch-up completes on the next
        // sync all the same, which is what a dropped push costs.
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Quiet")
        val posts = listOf("first", "second").map { post(a, g, it) }
        a.core.sync()
        world.windowPasses()

        val b = world.phone(userB)
        addMember(a, b, g)
        assertEquals("catching_up", phase(b, g))
        a.core.sync()
        // B's next sync reads its request itself and finishes.
        val done = b.core.sync()
        assertTrue(done.changed.contains(g))
        assertEquals("holder", phase(b, g))
        for (p in posts) {
            val o = b.core.readObject(g, p)!!
            assertEquals(userA, o.author)
            assertFalse(o.pending)
        }
        assertSame(withoutSecrets(a, g), withoutSecrets(b, g))
    }

    @Test
    fun `F16 joiners together`() = runBlocking {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Crowd")
        val posts = listOf("first", "second", "third").map { post(a, g, it) }
        a.core.sync()
        world.windowPasses()

        // Two links, then B and C join within the grace of each other: both
        // get the key and both wait on a holder (A does not sync in between,
        // or its first restore would already be in the window for the second).
        val b = world.phone(userB)
        val c = world.phone(userC)
        val links = listOf(a.core.createInvite(g, "member", 0L, 0), a.core.createInvite(g, "member", 0L, 0))
        a.core.sync()
        b.core.join(ORIGIN + links[0])
        c.core.join(ORIGIN + links[1])
        approve(a, b)
        approve(a, c)
        assertEquals(listOf(g), b.core.sync().keysReceived)
        assertEquals(listOf(g), c.core.sync().keysReceived)
        assertEquals("catching_up", phase(b, g))
        assertEquals("catching_up", phase(c, g))

        // One sync of A serves both: the second request is covered by the
        // first, so one upload is one request served.
        val served = a.core.sync()
        assertEquals(emptyList<SyncFailure>(), served.failures)
        assertEquals(1u, served.historyServed)
        for (joiner in listOf(b, c)) {
            val done = joiner.core.sync()
            assertTrue(done.changed.contains(g))
            assertEquals(0u, done.historyServed)
            assertEquals("holder", phase(joiner, g))
            for (p in posts) {
                val o = joiner.core.readObject(g, p)!!
                assertEquals(userA, o.author)
                assertFalse(o.pending)
            }
        }
        assertSame(b.core.listObjects(g), c.core.listObjects(g))
    }

    @Test
    fun `F17 start over`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Away")
        addMember(a, b, g)
        val p1 = post(b, g, "old")
        syncAll(b, a)

        // B edits its post offline and stays away; A writes on, a window
        // passes, A writes again, and the sweep drops B's row with the old rows.
        b.core.editObject(g, p1, ObjectBody.Post(Post("old, edited away")))
        val p2 = post(a, g, "meanwhile")
        a.core.sync()
        world.server.advance(WINDOW_MS + HOUR_MS)
        val p3 = post(a, g, "fresh")
        a.core.sync()
        world.server.sweep()

        val report = b.core.sync()
        assertEquals(listOf(g), report.startedOver)
        assertEquals(emptyList<SyncFailure>(), report.failures)
        assertEquals("catching_up", phase(b, g))
        // The window holds only the fresh row; the edit waits in the outbox.
        assertEquals(listOf(p3), b.core.listObjects(g).map { it.id })

        // A serves the history; B catches up and its edit lands, rebased onto
        // the row as it is now.
        a.core.sync()
        val done = b.core.sync()
        assertTrue(done.changed.contains(g))
        assertEquals(emptyList<String>(), done.startedOver)
        assertEquals("holder", phase(b, g))
        val edited = b.core.readObject(g, p1)!!
        assertFalse(edited.pending)
        assertEquals("old, edited away", body<ObjectBody.Post>(edited).v1.text)
        assertEquals("meanwhile", body<ObjectBody.Post>(b.core.readObject(g, p2)).v1.text)
        a.core.sync()
        assertEquals("old, edited away", body<ObjectBody.Post>(a.core.readObject(g, p1)).v1.text)
        assertSame(a.core.listObjects(g), b.core.listObjects(g))
    }
}
