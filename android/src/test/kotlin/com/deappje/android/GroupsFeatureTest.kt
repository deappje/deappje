package com.deappje.android

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.GroupView
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.SyncFailure

/** Feature suite, "Groups and membership" (docs/01-deappje/03-testing.md). */
class GroupsFeatureTest : HostCoreTest() {
    private val world = World(12)
    private val uuid = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

    private suspend fun group(p: Phone, g: String): GroupView? = p.core.listGroups().firstOrNull { it.id == g }

    @Test
    fun `F06 create`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val g = a.core.createGroup(null)
        assertTrue(g, uuid.matches(g))
        val profileId = a.core.createObject(g, null, profile("Us", "the three of us"))
        assertEquals(a.core.groupProfileId(g), profileId)
        // Before the sync: the key held, the profile pending.
        assertEquals(GroupView(g, null, true, "new", "admin"), group(a, g))
        val pending = a.core.readObject(g, profileId)!!
        assertTrue(pending.pending)
        assertEquals(0L, pending.seq)
        assertEquals(userA, pending.author)
        assertSame(profile("Us", "the three of us"), pending.body)
        val report = a.core.sync()
        assertTrue(report.changed.contains(g))
        assertEquals(emptyList<SyncFailure>(), report.failures)
        assertEquals(GroupView(g, null, true, "holder", "admin"), group(a, g))
        // The creator is an admin, holding key 1.
        val members = a.core.listMembers(g)
        assertEquals(1, members.size)
        assertEquals(Triple(g, userA, "admin"), Triple(members[0].groupId, members[0].userId, members[0].role))
        assertTrue(uuid.matches(members[0].id))
        assertEquals(listOf("k/$g/1"), a.storage.keys("k/$g/"))
        // The key, and the device it came from: this one, which minted it.
        assertEquals(32 + 16, a.storage.get("k/$g/1")!!.size)
        val objects = a.core.listObjects(g)
        assertEquals(1, objects.size)
        assertEquals(profileId, objects[0].id)
        assertEquals(1L, objects[0].seq)
        assertFalse(objects[0].pending)
        assertEquals("Us", body<ObjectBody.GroupProfile>(objects[0]).v1.name)
    }

    @Test
    fun `F07 join by invite`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        val p = post(a, g, "hello")
        a.core.sync()
        val link = invite(a, g)
        assertTrue(link, link.startsWith("$ORIGIN/join/"))
        assertTrue(link, Regex("/join/[a-z0-9]+#[a-z0-9]+$").containsMatchIn(link))

        val joined = b.core.join(link)
        assertEquals(g, joined.groupId)
        assertTrue(uuid.matches(joined.requestId))
        assertEquals(GroupView(g, null, false, "new", "member"), group(b, g))
        assertTrue(b.core.listObjects(g).isEmpty())

        // A sees B's request, the invite vouching for it, with B's fingerprint.
        val pending = a.core.pendingKeyRequests().filter { it.groupId == g }
        assertEquals(1, pending.size)
        val request = pending[0]
        assertEquals(joined.requestId, request.requestId)
        assertEquals(userB, request.userId)
        assertEquals("android", request.platform)
        assertEquals(true, request.inviteVerified)
        assertEquals(b.core.deviceId(), request.deviceId)
        assertEquals(b.core.fingerprint(), request.fingerprint)
        assertTrue(request.createdAtMs >= 0)
        tap(a, request)
        assertTrue(a.core.pendingKeyRequests().none { it.groupId == g })

        // B syncs: the key, then the rows.
        val report = b.core.sync()
        assertEquals(listOf(g), report.keysReceived)
        assertTrue(report.changed.contains(g))
        assertEquals(emptyList<SyncFailure>(), report.failures)
        assertEquals(GroupView(g, null, true, "holder", "member"), group(b, g))
        val seen = b.core.readObject(g, p)!!
        assertEquals(userA, seen.author)
        assertFalse(seen.pending)
        assertEquals("hello", body<ObjectBody.Post>(seen).v1.text)
        assertTrue(seen.seq > 0)
        assertEquals(listOf(userA to "admin", userB to "member"), b.core.listMembers(g).map { it.userId to it.role })
    }

    @Test
    fun `F08 roles`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Readers")
        addMember(a, b, g, "viewer")
        assertEquals(GroupView(g, null, true, "holder", "viewer"), group(b, g))
        assertEquals(listOf(userA to "admin", userB to "viewer"), b.core.listMembers(g).map { it.userId to it.role })
        // A viewer reads.
        val profileId = b.core.groupProfileId(g)
        assertSame(profile("Readers"), b.core.readObject(g, profileId)?.body)
        // Its writes are refused with `forbidden` before anything enters the
        // outbox: the core knows the caller's role from listGroups.
        val before = b.core.listObjects(g)
        assertTrue(failure { post(b, g, "a viewer's post") } is CoreException.Forbidden)
        assertTrue(failure { b.core.editObject(g, profileId, profile("Readers!")) } is CoreException.Forbidden)
        assertTrue(failure { b.core.deleteObject(g, profileId) } is CoreException.Forbidden)
        assertSame(before, b.core.listObjects(g))
        assertTrue(before.none { it.pending })
        val idle = b.core.sync()
        assertFalse(idle.changed.contains(g))
        assertEquals(emptyList<SyncFailure>(), idle.failures)
        a.core.sync()
        assertTrue(ofType<ObjectBody.Post>(a, g).isEmpty())

        // After setMemberRole and a sync (which tells the device its new
        // role) the same write lands.
        a.core.setMemberRole(g, userB, "member")
        assertTrue(failure { post(b, g, "a viewer's post") } is CoreException.Forbidden)
        b.core.sync()
        assertEquals("member", group(b, g)?.role)
        val p = post(b, g, "a viewer's post")
        assertTrue(b.core.readObject(g, p)!!.pending)
        val landed = b.core.sync()
        assertEquals(emptyList<SyncFailure>(), landed.failures)
        assertTrue(landed.changed.contains(g))
        assertFalse(b.core.readObject(g, p)!!.pending)
        a.core.sync()
        val seen = a.core.readObject(g, p)!!
        assertEquals(userB, seen.author)
        assertEquals("a viewer's post", body<ObjectBody.Post>(seen).v1.text)
    }

    @Test
    fun `F09 removal and rotation`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val a2 = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Shrinking")
        addMember(a, b, g)
        addOwnDevice(a, a2, g)
        val before = post(a, g, "before")
        syncAll(a, b, a2)
        assertNotNull(b.core.readObject(g, before))

        a.core.removeMember(g, userB)
        a.core.rotateKeys(g)
        assertEquals(listOf("k/$g/1", "k/$g/2"), a.storage.keys("k/$g/"))
        assertEquals(listOf(userA), a.core.listMembers(g).map { it.userId })
        val after = post(a, g, "after")
        a.core.sync()

        // B: the group is gone from its list, nothing new reaches it.
        val gone = b.core.sync()
        assertFalse(gone.changed.contains(g))
        assertFalse(gone.keysReceived.contains(g))
        assertNull(group(b, g))
        assertNull(b.core.readObject(g, after))
        assertFalse(b.core.listObjects(g).any { it.id == after })
        assertEquals(listOf("k/$g/1"), b.storage.keys("k/$g/"))

        // A2 receives the new generation and reads what A wrote under it.
        val rotated = a2.core.sync()
        assertEquals(listOf(g), rotated.keysReceived)
        assertEquals(emptyList<SyncFailure>(), rotated.failures)
        assertEquals(listOf("k/$g/1", "k/$g/2"), a2.storage.keys("k/$g/"))
        val seen = a2.core.readObject(g, after)!!
        assertEquals(userA, seen.author)
        assertEquals("after", body<ObjectBody.Post>(seen).v1.text)
        assertSame(a.core.listObjects(g), a2.core.listObjects(g))
    }

    @Test
    fun `F10 leave`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Leaving")
        addMember(a, b, g)
        val bp = post(b, g, "B's post")
        syncAll(b, a)

        b.core.leaveGroup(g)
        assertNull(group(b, g))
        assertTrue(b.core.listObjects(g).isEmpty())
        assertTrue(b.storage.keys("k/$g/").isEmpty())
        assertEquals(listOf(userA), a.core.listMembers(g).map { it.userId })
        val report = b.core.sync()
        assertFalse(report.changed.contains(g))
        assertEquals(emptyList<SyncFailure>(), report.failures)
        // What B wrote stays with the group.
        a.core.sync()
        assertEquals(userB, a.core.readObject(g, bp)?.author)
    }

    @Test
    fun `F11 members`() = runBlocking {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val c = world.phone(userC)
        val g = newGroup(a, "All of us")
        world.server.advance(1_000)
        addMember(a, b, g)
        world.server.advance(1_000)
        addMember(a, c, g, "admin")

        val members = a.core.listMembers(g)
        assertEquals(listOf(userA to "admin", userB to "member", userC to "admin"), members.map { it.userId to it.role })
        for (m in members) {
            assertTrue(uuid.matches(m.id))
            assertEquals(g, m.groupId)
        }
        // Joined in that order, a second apart; the order is the joining order.
        assertTrue(members[1].joinedAtMs - members[0].joinedAtMs >= 1_000)
        assertTrue(members[2].joinedAtMs - members[1].joinedAtMs >= 1_000)
        // Stable: the same again, and the same from every device.
        assertEquals(members, a.core.listMembers(g))
        assertEquals(members, b.core.listMembers(g))
        assertEquals(members, c.core.listMembers(g))
    }

    @Test
    fun `F12 profile`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g, "admin")
        val pid = a.core.groupProfileId(g)
        assertEquals(pid, b.core.groupProfileId(g))

        // Offline, two admins edit different fields; both edits survive.
        a.core.editObject(g, pid, profile("Us two", ""))
        b.core.editObject(g, pid, profile("Us", "a description"))
        a.core.sync()
        val rebased = b.core.sync()
        assertTrue(rebased.invalid.isEmpty())
        assertEquals(emptyList<SyncFailure>(), rebased.failures)
        a.core.sync()
        val merged = profile("Us two", "a description")
        assertSame(merged, a.core.readObject(g, pid)?.body)
        assertSame(merged, b.core.readObject(g, pid)?.body)
        assertFalse(b.core.readObject(g, pid)!!.pending)

        // The same field: the later push wins.
        a.core.editObject(g, pid, profile("A's name", "a description"))
        b.core.editObject(g, pid, profile("B's name", "a description"))
        a.core.sync()
        b.core.sync()
        a.core.sync()
        assertSame(profile("B's name", "a description"), a.core.readObject(g, pid)?.body)
        assertSame(profile("B's name", "a description"), b.core.readObject(g, pid)?.body)
    }
}
