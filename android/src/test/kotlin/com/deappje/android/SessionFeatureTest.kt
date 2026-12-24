package com.deappje.android

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.GroupView
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.SyncFailure

/**
 * Feature suite, "Session and device" (docs/01-deappje/03-testing.md): the
 * bindings the app uses over the in-memory ModelServer, every seam in memory.
 */
class SessionFeatureTest : HostCoreTest() {
    private val world = World(11)

    @Test
    fun `F01 sign in`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val identity = a.core.restoreSession()
        assertEquals(userA, identity?.id)
        assertEquals("$userA@example", identity?.email)
        assertEquals(userA, a.core.userId())
        // Without a token there is no session: nobody.
        val nobody = world.anonymous()
        assertNull(nobody.core.restoreSession())
        assertNull(nobody.core.userId())
    }

    @Test
    fun `F02 register`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val deviceId = a.core.deviceId()
        val fingerprint = a.core.fingerprint()
        assertTrue(deviceId, Regex("^[0-9a-f-]{36}$").matches(deviceId))
        assertTrue(fingerprint, Regex("^[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4}$").matches(fingerprint))
        // The world registered once; twice more is still one device.
        a.core.registerDevice(World.PLATFORM)
        a.core.registerDevice(World.PLATFORM)
        assertEquals(deviceId, a.core.deviceId())
        assertEquals(fingerprint, a.core.fingerprint())
        assertEquals(deviceId, a.secrets.getSecret("device_id"))
        // One device on the server: a second phone of the same user sees one
        // request from it, under that id and fingerprint, when it asks for keys.
        val a2 = world.phone(userA)
        val g = newGroup(a2, "Mine")
        a.core.sync()
        val pending = a2.core.pendingKeyRequests().filter { it.groupId == g }
        assertEquals(listOf(Triple(deviceId, fingerprint, "android")), pending.map { Triple(it.deviceId, it.fingerprint, it.platform) })
    }

    @Test
    fun `F03 reopen`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Kept")
        post(a, g, "before the reopen")
        a.core.sync()
        val deviceId = a.core.deviceId()
        val fingerprint = a.core.fingerprint()
        val before = a.core.listObjects(g)
        assertEquals(2, before.size)
        val keys = a.storage.keys("k/$g/")
        assertEquals(listOf("k/$g/1"), keys)
        a.core.close()

        // The same storage, secrets and key: the same device, signed in still.
        val again = world.phone(userA, a.kept)
        assertEquals(deviceId, again.core.deviceId())
        assertEquals(fingerprint, again.core.fingerprint())
        assertEquals(keys, again.storage.keys("k/$g/"))
        assertSame(before, again.core.listObjects(g))
        assertEquals(GroupView(g, null, true, "holder", "admin"), again.core.listGroups().first { it.id == g })
        // And it goes on as that device: a sync changes nothing, a post lands.
        val report = again.core.sync()
        assertEquals(emptyList<String>(), report.keysReceived)
        assertEquals(emptyList<String>(), report.startedOver)
        assertEquals(emptyList<SyncFailure>(), report.failures)
        post(again, g, "after the reopen")
        again.core.sync()
        assertEquals(3, again.core.listObjects(g).size)
    }

    @Test
    fun `F04 logout`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Gone")
        a.core.logout()
        assertNull(a.core.restoreSession())
        assertNull(a.core.userId())
        assertNull(a.secrets.getSecret("session_token"))
        assertTrue(failure { post(a, g, "nobody's") } is CoreException.NotSignedIn)
        assertEquals(1, a.core.listObjects(g).size)
        // The server no longer knows the phone either.
        val listing = failure { a.core.listGroups() }
        assertEquals("permission_denied", (listing as CoreException.Api).code)
    }

    @Test
    fun `F05 outage`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Flaky")
        val p = post(a, g, "written offline")
        val before = a.core.listObjects(g)
        val written = before.first { it.id == p }
        assertTrue(written.pending)
        assertEquals(0L, written.seq)

        world.server.setOutage(true)
        val e = failure { a.core.sync() }
        assertEquals("unavailable", (e as CoreException.Api).code)
        // The store is as it was; the outbox keeps the write.
        assertSame(before, a.core.listObjects(g))
        assertTrue(a.core.readObject(g, p)!!.pending)

        world.server.setOutage(false)
        val report = a.core.sync()
        assertEquals(listOf(g), report.changed)
        assertEquals(emptyList<SyncFailure>(), report.failures)
        val landed = a.core.readObject(g, p)!!
        assertFalse(landed.pending)
        assertEquals("written offline", body<ObjectBody.Post>(landed).v1.text)
        assertTrue(landed.seq > 0)
    }
}
