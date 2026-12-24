package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.Phone
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.model.AppModel
import com.deappje.android.model.Fix
import com.deappje.android.model.GroupPage
import com.deappje.android.model.MemoryPositioning
import com.deappje.android.model.PositionAccess
import com.deappje.android.model.Screen
import com.deappje.android.model.ShareFor
import com.deappje.android.model.Stage
import com.deappje.android.model.ago
import com.deappje.android.model.locationFix
import com.deappje.android.model.setRole
import com.deappje.android.model.shareLocation
import com.deappje.android.model.shareQuestion
import com.deappje.android.model.showPage
import com.deappje.android.model.stopAllSharing
import com.deappje.android.model.stopSharing
import com.deappje.android.newGroup
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset

/**
 * Feature suite, "The map": live location on the phone (F99), with the
 * positioning in memory. Until the map exists the members' positions are
 * words on the members page; the pins come with the map.
 */
class LiveLocationFeatureTest : HostCoreTest() {
    private val world = World(61)

    private val minute = 60_000L

    /** A phone's app with its positioning in memory, on the world's clock: what a share's end is reckoned from. */
    private suspend fun app(phone: Phone, positioning: MemoryPositioning): AppModel =
        AppModel(phone.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, now = world.clock::nowMs, positioning = positioning).also { it.start() }

    /** The phone is somewhere: while its positioning is on, the platform hands the fix over; while it is off there is none. */
    private suspend fun MemoryPositioning.at(app: AppModel, lat: Double, lng: Double) {
        if (on) app.locationFix(Fix(lat, lng, 8.0, world.clock.nowMs()))
    }

    @Test
    fun `F99 live location - sharing for a set time shows the notice with its end and a stop, the fixes reach the core while it runs and stop with it, the others' positions show with their age, and one past its end is gone`() = runBlocking {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val c = world.phone(userC)
        val g = newGroup(a, "Family")
        addMember(a, b, g)
        addMember(a, c, g, role = "viewer")
        val positionsA = MemoryPositioning()
        val positionsB = MemoryPositioning()
        val appA = app(a, positionsA)
        val appB = app(b, positionsB)
        val appC = app(c, MemoryPositioning())
        for (app in listOf(appA, appB, appC)) app.open(Screen.Group(g))
        appB.showPage(GroupPage.Members)
        fun positionOfA() = appB.state.value.group!!.members.single { it.userId == userA }.position

        // Nothing shared: no notice, no positioning, nobody's position.
        assertTrue(appA.state.value.canShare)
        assertTrue(appA.state.value.sharing.isEmpty())
        assertFalse(positionsA.on)
        assertNull(positionOfA())
        // What the person is told before anything goes: what is shared, with whom, for how long.
        val asked = shareQuestion("Family", ShareFor.FifteenMinutes)
        assertTrue(asked, asked.startsWith("For 15 minutes, the members of Family see where this phone is"))
        assertEquals(listOf("15 minutes", "1 hour", "8 hours"), ShareFor.entries.map { it.title })

        // A shares for 15 minutes: every screen's notice names the group and the end, and positioning is on.
        val asOf = world.clock.nowMs()
        appA.shareLocation(ShareFor.FifteenMinutes)
        assertNull(appA.state.value.notice)
        val shared = appA.state.value.sharing.single()
        assertEquals(g, shared.groupId)
        assertEquals("Family", shared.groupName)
        assertTrue(shared.untilMs - asOf in 15 * minute..15 * minute + minute)
        assertEquals(listOf(shared), positionsA.sharing)
        appA.open(Screen.Groups)
        assertEquals(listOf(shared), appA.state.value.sharing)
        appA.open(Screen.Group(g))

        // The first fix reaches the core and goes out; B's members page says A shares, how long ago and until when.
        positionsA.at(appA, 52.3731, 4.8922)
        appB.refresh()
        val first = positionOfA()
        assertNotNull(first)
        assertEquals(shared.untilMs, first!!.untilMs)
        assertTrue(first.ageMs < minute)
        assertEquals("just now", ago(first.ageMs))
        // A's own row says it too, and the viewer reads it like anyone.
        appA.showPage(GroupPage.Members)
        assertNotNull(appA.state.value.group!!.members.single { it.me }.position)
        appC.refresh()
        appC.showPage(GroupPage.Members)
        assertEquals(shared.untilMs, appC.state.value.group!!.members.single { it.userId == userA }.position?.untilMs)

        // Three minutes on the page shows the position's age; a fix far away is written and the age starts again.
        world.clock.advance(3 * minute)
        appB.refresh()
        assertEquals("3 minutes ago", ago(positionOfA()!!.ageMs))
        positionsA.at(appA, 52.3600, 4.9000)
        appB.refresh()
        assertTrue(positionOfA()!!.ageMs < minute)
        assertEquals(52.3600, b.core.liveLocations(g).single().geo.lat, 1e-9)

        // A stops it: the notice goes, positioning stops, and B's page no longer says A shares.
        appA.stopSharing(g)
        assertTrue(appA.state.value.sharing.isEmpty())
        assertFalse(positionsA.on)
        appB.refresh()
        assertNull(positionOfA())
        // With positioning off there are no fixes; one that was on its way anyway writes nothing.
        positionsA.at(appA, 52.0, 4.0)
        appA.locationFix(Fix(52.0, 4.0, 8.0, world.clock.nowMs()))
        appB.refresh()
        assertNull(positionOfA())
        assertTrue(b.core.liveLocations(g).isEmpty())

        // B shares for 15 minutes; A sees it. Past its end B's position is gone from A's page, whether or not B's
        // phone took it down, and B's notice and positioning end at the refresh its positioning asks for at the end.
        appB.shareLocation(ShareFor.FifteenMinutes)
        val untilB = appB.state.value.sharing.single().untilMs
        assertEquals(untilB, positionsB.sharing.single().untilMs)
        positionsB.at(appB, 48.8566, 2.3522)
        appA.refresh()
        assertEquals(untilB, appA.state.value.group!!.members.single { it.userId == userB }.position?.untilMs)
        world.clock.advance(16 * minute)
        appA.refresh()
        assertNull(appA.state.value.group!!.members.single { it.userId == userB }.position)
        appB.refresh()
        assertTrue(appB.state.value.sharing.isEmpty())
        assertFalse(positionsB.on)
        assertEquals("Sharing your position with Family has ended.", appB.state.value.notice)
        assertTrue(a.core.liveLocations(g).isEmpty())

        // A share that runs moves its end when shared again, for 8 hours at most; the notification's Stop ends it.
        appA.shareLocation(ShareFor.OneHour)
        appA.shareLocation(ShareFor.EightHours)
        assertTrue(appA.state.value.sharing.single().untilMs - world.clock.nowMs() in 8 * 60 * minute - minute..8 * 60 * minute)
        appA.stopAllSharing()
        assertTrue(appA.state.value.sharing.isEmpty())
        assertFalse(positionsA.on)

        // A fix at its end ends the share there and then, said once.
        appA.dismissNotice()
        appA.shareLocation(ShareFor.FifteenMinutes)
        positionsA.at(appA, 52.3731, 4.8922)
        world.clock.advance(15 * minute)
        positionsA.at(appA, 52.3731, 4.8922)
        assertTrue(appA.state.value.sharing.isEmpty())
        assertFalse(positionsA.on)
        assertEquals("Sharing your position with Family has ended.", appA.state.value.notice)
        appB.refresh()
        assertNull(positionOfA())
    }

    @Test
    fun `F99 live location - a phone that may not use its position shares nothing and says why, a viewer is offered no share, and signing out stops it`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Family")
        addMember(a, b, g)
        val positionsA = MemoryPositioning(PositionAccess.Refused)
        val appA = app(a, positionsA)
        val appB = app(b, MemoryPositioning())
        for (app in listOf(appA, appB)) app.open(Screen.Group(g))

        // The person said no to the phone's question: sharing stays off, and the notice says why and where to change it.
        appA.shareLocation(ShareFor.OneHour)
        assertTrue(appA.state.value.sharing.isEmpty())
        assertFalse(positionsA.on)
        assertTrue(appA.state.value.notice, appA.state.value.notice!!.startsWith("Your position is not shared: this phone does not let deappje use its location."))
        assertTrue(a.core.sharing().isEmpty())
        // The phone's location switched off is said as that.
        positionsA.access = PositionAccess.Off
        appA.shareLocation(ShareFor.OneHour)
        assertTrue(appA.state.value.sharing.isEmpty())
        assertEquals("Your position is not shared: this phone's location is switched off. Switch it on and share again.", appA.state.value.notice)

        // Allowed, it shares; a viewer is offered no write, so no share (the core refuses one anyway).
        positionsA.access = PositionAccess.Allowed
        appA.shareLocation(ShareFor.OneHour)
        positionsA.at(appA, 52.3731, 4.8922)
        appA.setRole(userB, "viewer")
        appB.refresh()
        assertFalse(appB.state.value.group!!.canWrite)
        appB.shareLocation(ShareFor.OneHour)
        assertTrue(appB.state.value.sharing.isEmpty())

        // Signing out stops sharing: positioning off, and the position taken down for the others.
        appA.logout()
        assertEquals(Stage.SignIn, appA.state.value.stage)
        assertFalse(positionsA.on)
        assertTrue(appA.state.value.sharing.isEmpty())
        appB.refresh()
        appB.showPage(GroupPage.Members)
        assertNull(appB.state.value.group!!.members.single { it.userId == userA }.position)
    }
}
