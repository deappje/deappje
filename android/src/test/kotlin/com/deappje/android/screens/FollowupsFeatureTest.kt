package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.model.AppModel
import com.deappje.android.model.GroupPage
import com.deappje.android.model.MemoryPreferences
import com.deappje.android.model.Picked
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.Stage
import com.deappje.android.model.comment
import com.deappje.android.model.createInvite
import com.deappje.android.model.createList
import com.deappje.android.model.deletePost
import com.deappje.android.model.dismissRefused
import com.deappje.android.model.openPhoto
import com.deappje.android.model.post
import com.deappje.android.model.renameList
import com.deappje.android.model.setRole
import com.deappje.android.model.showPage
import com.deappje.android.model.showSection
import com.deappje.android.newGroup
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.ServerPart
import java.time.ZoneOffset

/**
 * Feature suite, "Screens": what the screens do when the server takes a
 * write back for good, and when a part of it is down.
 */
class FollowupsFeatureTest : HostCoreTest() {
    private val world = World(41)

    @Test
    fun `F44 refused for good - what the server would not take is undone and told with the words that did not go`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        val kept = MemoryPreferences()
        val appB = AppModel(b.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, preferences = kept).also { it.start() }
        for (app in listOf(appA, appB)) app.open(Screen.Group(g))
        fun groupB() = appB.state.value.group!!

        // B, a member, has a post with a comment under it, and a list.
        appB.post("mine to delete")
        val mine = groupB().posts.single().id
        appB.comment(mine, "under it")
        appB.showSection(Section.Lists)
        appB.createList("Shopping")
        val list = groupB().lists.single().id
        appA.refresh()

        // Without a network B renames the list, writes a new post and deletes its own.
        world.server.setOffline(true)
        appB.renameList(list, "Groceries")
        appB.showSection(Section.Timeline)
        appB.post("written on the train")
        appB.deletePost(mine)
        assertEquals(listOf("written on the train" to true), groupB().posts.map { it.text to it.pending })
        assertTrue(appB.state.value.refused.isEmpty())

        // Meanwhile A makes B a viewer. An outage is no refusal; the sync that reaches the server is.
        world.server.setOffline(false)
        appA.setRole(userB, "viewer")
        appB.refresh()
        val refused = appB.state.value.refused
        assertEquals(
            setOf(Triple("create", "post", "written on the train"), Triple("edit", "list", "Groceries"), Triple("delete", "post", null)),
            refused.map { Triple(it.write, it.what, it.words) }.toSet(),
        )
        assertEquals(
            setOf("Not sent: your new post.", "Not saved: your change to the list.", "Not deleted: the post is back."),
            refused.map { it.told }.toSet(),
        )
        assertTrue(refused.all { it.groupName == "Us" && it.groupId == g && it.reason.isNotBlank() })

        // Everything is as the server has it: the new post gone, the deleted one back with its comment, the list's title as it was.
        assertEquals(listOf("mine to delete" to false), groupB().posts.map { it.text to it.pending })
        assertEquals(listOf("under it"), groupB().posts.single().comments.map { it.text })
        appB.showSection(Section.Lists)
        assertEquals(listOf("Shopping" to false), groupB().lists.map { it.title to it.pending })
        assertFalse(groupB().canWrite)
        assertNull(appB.state.value.syncError)

        // The next sync refuses nothing more, and what was refused stays told until it is seen.
        appB.refresh()
        assertEquals(3, appB.state.value.refused.size)
        // Also when the app is closed first: a sync names a refusal once, so the phone keeps it.
        val reopened = AppModel(world.reopened(b).core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, preferences = kept).also { it.start() }
        assertEquals(refused.toSet(), reopened.state.value.refused.toSet())
        reopened.dismissRefused()
        assertTrue(reopened.state.value.refused.isEmpty())
        assertTrue(kept.keys("refused/").isEmpty())
        reopened.refresh()
        assertTrue(reopened.state.value.refused.isEmpty())
    }

    @Test
    fun `F18 parts of the server down - the app says what it could not reach, shows what the phone holds and keeps what was written`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val codec = ImageIoCodec()
        val appA = AppModel(a.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, images = codec).also { it.start() }
        val appB = AppModel(b.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, images = codec).also { it.start() }
        for (app in listOf(appA, appB)) app.open(Screen.Group(g))
        fun groupB() = appB.state.value.group!!
        appA.post("with a photo", listOf(Picked(ImageIoCodec.fixedImage(640, 480))))
        appB.refresh()
        val photo = groupB().posts.single().photos.single()
        assertEquals(2, groupB().members.size)

        // The group service down: no sync, so the app is as good as offline. What the phone holds is shown,
        // the members as last heard, and a write waits.
        world.server.setOutageOf(ServerPart.GROUP, true)
        appB.post("while the group service was down")
        assertTrue(appB.state.value.offline)
        assertNull(appB.state.value.notice)
        assertEquals(listOf("Us"), appB.state.value.groups.map { it.name })
        assertEquals(2, groupB().members.size)
        assertEquals(listOf(true, false), groupB().posts.map { it.pending })
        world.server.setOutageOf(ServerPart.GROUP, false)
        appB.refresh()
        assertFalse(appB.state.value.offline)
        assertTrue(groupB().posts.none { it.pending })

        // The relay down: the sync answers, with the group among what failed. The app is not offline, it says what failed.
        world.server.setOutageOf(ServerPart.RELAY, true)
        appB.post("while the relay was down")
        assertNotNull(appB.state.value.syncError)
        assertTrue(groupB().posts.first().pending)
        world.server.setOutageOf(ServerPart.RELAY, false)
        appB.refresh()
        assertNull(appB.state.value.syncError)
        assertFalse(appB.state.value.offline)
        assertTrue(groupB().posts.none { it.pending })

        // The device service down: the write waits all the same and lands when it is back.
        world.server.setOutageOf(ServerPart.DEVICE, true)
        appB.post("while the device service was down")
        assertTrue(appB.state.value.offline || appB.state.value.syncError != null)
        assertNull(appB.state.value.notice)
        world.server.setOutageOf(ServerPart.DEVICE, false)
        appB.refresh()
        assertFalse(appB.state.value.offline)
        assertNull(appB.state.value.syncError)
        assertEquals(4, groupB().posts.size)
        assertTrue(groupB().posts.none { it.pending })

        // The bucket or the storage service down: a file that is there is not said to be gone, and nobody is asked for it.
        for (part in listOf(ServerPart.BUCKET, ServerPart.STORAGE)) {
            world.server.setOutageOf(part, true)
            appB.openPhoto(photo.id)
            assertNull(part.name, groupB().photoFull)
            assertNull(part.name, appB.state.value.notice)
            appB.openPhoto(null)
            world.server.setOutageOf(part, false)
        }
        appA.refresh()
        appB.refresh()
        appB.openPhoto(photo.id)
        assertNotNull(groupB().photoFull)
        assertNull(appB.state.value.notice)

        // The sign-in service down at the start: the app opens as who it last was.
        world.server.setOutageOf(ServerPart.KRATOS, true)
        val cold = AppModel(world.reopened(b).core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC)
        cold.start()
        assertEquals(Stage.SignedIn, cold.state.value.stage)
        assertEquals(userB, cold.state.value.userId)
        // Who is signed in is as last heard; the rest of the server answers, so what is shown is fresh.
        assertFalse(cold.state.value.offline)
        assertEquals(listOf("Us"), cold.state.value.groups.map { it.name })
        world.server.setOutageOf(ServerPart.KRATOS, false)
        cold.refresh()
        assertFalse(cold.state.value.offline)
    }

    @Test
    fun `F19 as last heard - a viewer opens the app without a network, sees the group and its members, and is offered no write`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        for (app in listOf(appA, appB)) app.open(Screen.Group(g))
        appA.post("for everyone to read")
        appA.setRole(userB, "viewer")
        appB.refresh()
        assertFalse(appB.state.value.group!!.canWrite)

        // The phone is opened again with no network at all.
        world.server.setOffline(true)
        val cold = AppModel(world.reopened(b).core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC)
        cold.start()
        assertEquals(Stage.SignedIn, cold.state.value.stage)
        assertTrue(cold.state.value.offline)
        assertEquals(listOf("Us" to "viewer"), cold.state.value.groups.map { it.name to it.view.role })
        cold.open(Screen.Group(g))
        val group = cold.state.value.group!!
        // The role is as last heard, so no write is offered; the members are as last heard too.
        assertFalse(group.canWrite)
        assertFalse(group.canInvite)
        assertEquals(setOf(userA to "admin", userB to "viewer"), group.members.map { it.userId to it.role }.toSet())
        assertEquals(listOf("for everyone to read"), group.posts.map { it.text })
        // And one made anyway is refused by the core before the outbox, network or not.
        cold.post("a viewer writes")
        assertNotNull(cold.state.value.notice)
        assertEquals(listOf("for everyone to read" to false), cold.state.value.group!!.posts.map { it.text to it.pending })
        world.server.setOffline(false)
    }

    @Test
    fun `F52 first start - a phone the server has only a session of registers itself, makes a group and is joined`() = runBlocking {
        val (userA, userB) = world.users()
        // Nothing but the session: the app asks who it is, registers the device and syncs, in that order.
        val appA = AppModel(world.fresh(userA).core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC).also { it.start() }
        assertEquals(Stage.SignedIn, appA.state.value.stage)
        assertEquals(userA, appA.state.value.userId)
        assertFalse(appA.state.value.offline)
        assertNull(appA.state.value.syncError)
        assertNull(appA.state.value.notice)
        appA.createGroup("Family")
        assertNull(appA.state.value.notice)
        val g = appA.state.value.groups.single().view.id
        appA.open(Screen.Group(g))
        appA.post("the first post")
        assertEquals(listOf("the first post" to false), appA.state.value.group!!.posts.map { it.text to it.pending })

        // A second fresh phone joins through a link and is approved.
        val b = world.fresh(userB)
        val appB = AppModel(b.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC).also { it.start() }
        appA.showPage(GroupPage.Invite)
        appA.createInvite("member")
        val link = appA.state.value.group!!.invite!!.link
        appB.join(link)
        assertTrue(appB.state.value.notice, appB.state.value.notice!!.startsWith("Joined; waiting for a member to approve this device."))
        appA.refresh()
        appA.open(Screen.Approvals)
        assertEquals(listOf(Triple("Family", false, true as Boolean?)), appA.state.value.pending.map { Triple(it.groupName, it.own, it.request.inviteVerified) })
        appA.state.value.pending.forEach { appA.approve(it.request.requestId) }
        assertTrue(appA.state.value.pending.isEmpty())
        appB.refresh()
        appB.open(Screen.Group(g))
        assertEquals(listOf("the first post"), appB.state.value.group!!.posts.map { it.text })
    }
}
