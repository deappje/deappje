package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.assertSame
import com.deappje.android.body
import com.deappje.android.invite
import com.deappje.android.newGroup
import com.deappje.android.ofType
import com.deappje.android.post
import com.deappje.android.profile
import com.deappje.android.syncAll
import com.deappje.android.model.AppModel
import com.deappje.android.model.Screen
import com.deappje.android.model.WakeUpTarget
import com.deappje.android.model.WakeUps
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Feature suite, "Wake-ups" (docs/01-deappje/03-testing.md): the shell's
 * push dispatcher. A payload is the string map `device` sends
 * (nanoservices/device/src/push.rs); every reason is a call the shell makes
 * anyway (core/AGENTS.md, "Wake-ups").
 */
class WakeUpsFeatureTest : HostCoreTest() {
    private class Recorder : WakeUpTarget {
        val calls = ArrayList<String>()

        override suspend fun sync() {
            calls += "sync"
        }

        override suspend fun pendingKeyRequests() {
            calls += "pendingKeyRequests"
        }

        override suspend fun historyReady(requestId: String, throughSeq: Long, complete: Boolean) {
            calls += "historyReady($requestId, $throughSeq, $complete)"
        }
    }

    private val group = "10000000-0000-4000-8000-0000000000aa"
    private val request = "10000000-0000-4000-8000-0000000000bb"

    @Test
    fun `F50 the dispatcher`() = runBlocking {
        val target = Recorder()
        val logged = ArrayList<String>()
        val wakeUps = WakeUps(target) { logged += it }
        suspend fun calls(payload: Map<String, String>): List<String> {
            target.calls.clear()
            val acted = wakeUps.dispatch(payload)
            assertEquals(target.calls.isNotEmpty(), acted)
            return target.calls.toList()
        }

        // head, keys, rotate and history call sync, whatever ids they carry.
        assertEquals(listOf("sync"), calls(mapOf("reason" to "head", "group_id" to group, "head_seq" to "12")))
        assertEquals(listOf("sync"), calls(mapOf("reason" to "keys", "group_id" to group, "request_id" to request)))
        assertEquals(listOf("sync"), calls(mapOf("reason" to "rotate", "group_id" to group)))
        assertEquals(listOf("sync"), calls(mapOf("reason" to "history", "request_id" to request, "group_id" to group, "from_seq" to "1", "to_seq" to "9")))
        // key_request refreshes the pending list.
        assertEquals(listOf("pendingKeyRequests"), calls(mapOf("reason" to "key_request", "group_id" to group, "request_id" to request)))
        // history_ready hands its payload to the core, then syncs.
        assertEquals(
            listOf("historyReady($request, 41, true)", "sync"),
            calls(mapOf("reason" to "history_ready", "request_id" to request, "through_seq" to "41", "complete" to "true")),
        )
        assertEquals(
            listOf("historyReady($request, 7, false)", "sync"),
            calls(mapOf("reason" to "history_ready", "request_id" to request, "through_seq" to "7", "complete" to "false")),
        )
        assertTrue(logged.toString(), logged.isEmpty())

        // An unknown reason is ignored, quietly: a newer server may know more.
        assertEquals(emptyList<String>(), calls(mapOf("reason" to "birthday", "group_id" to group)))
        assertTrue(logged.toString(), logged.isEmpty())

        // A malformed payload is ignored and logged.
        val malformed = listOf(
            emptyMap(),
            mapOf("group_id" to group),
            mapOf("reason" to "history_ready"),
            mapOf("reason" to "history_ready", "request_id" to "not-an-id", "through_seq" to "41", "complete" to "true"),
            mapOf("reason" to "history_ready", "request_id" to request, "through_seq" to "many", "complete" to "true"),
            mapOf("reason" to "history_ready", "request_id" to request, "through_seq" to "41", "complete" to "yes"),
        )
        for ((n, payload) in malformed.withIndex()) {
            assertEquals(payload.toString(), emptyList<String>(), calls(payload))
            assertEquals(payload.toString(), n + 1, logged.size)
        }
        assertTrue(logged.all { it.startsWith("wake-up ignored") })
    }

    @Test
    fun `F50 over the app's model`() = runBlocking {
        // The dispatcher the app wires (AppGraph) is over its model: a
        // wake-up moves the screens without the timer.
        val world = World(17)
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val app = app(b)
        app.open(Screen.Group(g))
        val wakeUps = WakeUps(app)
        assertTrue(app.state.value.group!!.timeline.isEmpty())

        // `head`: A posted; B's open timeline has it after the wake-up.
        post(a, g, "wake up")
        a.core.sync()
        assertTrue(wakeUps.dispatch(mapOf("reason" to "head", "group_id" to g, "head_seq" to "3")))
        assertEquals(listOf("wake up"), app.state.value.group!!.timeline.map { it.text })

        // `key_request`: a second phone of B's user asks; the approval shows.
        val b2 = world.phone(userB)
        b2.core.sync()
        assertTrue(app.state.value.pending.isEmpty())
        assertTrue(wakeUps.dispatch(mapOf("reason" to "key_request", "group_id" to g, "request_id" to request)))
        assertEquals(listOf(b2.core.fingerprint()), app.state.value.pending.map { it.request.fingerprint })

        // A push that starts the app arrives before the session is back: it waits for the start, then syncs.
        post(a, g, "while the app was closed")
        a.core.sync()
        val cold = AppModel(b.core, ORIGIN, "test", "software X25519")
        val coldWakeUps = WakeUps(cold)
        val woken = async { coldWakeUps.dispatch(mapOf("reason" to "head", "group_id" to g, "head_seq" to "5")) }
        yield()
        assertFalse(woken.isCompleted)
        cold.start()
        assertTrue(woken.await())
        cold.open(Screen.Group(g))
        assertEquals(listOf("while the app was closed", "wake up"), cold.state.value.group!!.timeline.map { it.text })

        // Signed out, a wake-up does nothing at all.
        app.logout()
        assertTrue(wakeUps.dispatch(mapOf("reason" to "head", "group_id" to g, "head_seq" to "4")))
        assertFalse(app.state.value.signedIn)
        assertNull(app.state.value.notice)
    }
}
