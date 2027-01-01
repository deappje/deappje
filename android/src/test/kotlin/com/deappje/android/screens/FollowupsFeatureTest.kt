package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.model.AppModel
import com.deappje.android.model.ExpenseForm
import com.deappje.android.model.GroupPage
import com.deappje.android.model.MemoryPreferences
import com.deappje.android.model.Picked
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.Stage
import com.deappje.android.model.UploadQuality
import com.deappje.android.model.addMember
import com.deappje.android.model.addPhotos
import com.deappje.android.model.approvePairing
import com.deappje.android.model.closeNote
import com.deappje.android.model.comment
import com.deappje.android.model.createInvite
import com.deappje.android.model.createList
import com.deappje.android.model.createNote
import com.deappje.android.model.deletePost
import com.deappje.android.model.dismissRefused
import com.deappje.android.model.draftNote
import com.deappje.android.model.leaveGroup
import com.deappje.android.model.openNote
import com.deappje.android.model.openPhoto
import com.deappje.android.model.post
import com.deappje.android.model.removeMember
import com.deappje.android.model.renameList
import com.deappje.android.model.saveExpense
import com.deappje.android.model.saveProfile
import com.deappje.android.model.sendMessage
import com.deappje.android.model.setGroupUploadQuality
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
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.ServerPart
import java.time.LocalDate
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

        // B, a member, has a post with a comment under it, a list and a note.
        appB.post("mine to delete")
        val mine = groupB().posts.single().id
        appB.comment(mine, "under it")
        appB.showSection(Section.Notes)
        appB.createNote("Plan")
        appB.closeNote()
        val note = groupB().notes.single().id
        appB.showSection(Section.Lists)
        appB.createList("Shopping")
        val list = groupB().lists.single().id
        appA.refresh()

        // Without a network B writes in the note, renames the list, writes a new post and deletes its own.
        world.server.setOffline(true)
        appB.showSection(Section.Notes)
        appB.openNote(note)
        appB.draftNote("bring the tent\n")
        appB.closeNote()
        appB.showSection(Section.Lists)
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
        // A note's writing is bytes the shell never reads: what it said comes with the refusal, as B had it.
        assertEquals(
            setOf(
                Triple("create", "post", "written on the train"),
                Triple("edit", "list", "Groceries"),
                Triple("delete", "post", null),
                Triple("create", "writing in a note", "bring the tent\n"),
            ),
            refused.map { Triple(it.write, it.what, it.words) }.toSet(),
        )
        assertEquals(
            setOf("Not sent: your new post.", "Not saved: your change to the list.", "Not deleted: the post is back.", "Not sent: your new writing in a note."),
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
        assertEquals(4, appB.state.value.refused.size)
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
    fun `F35 a newer object, in words - an edit the core refuses says to update the app`() {
        // The in-memory server hands out no newer schema versions (ObjectsFeatureTest skips F35), so this is the
        // words alone: the core refuses the edit before the outbox, and the person is told why and what to do.
        assertEquals(
            "This was changed in a newer version of deappje. Update the app to edit it.",
            AppModel.describe(CoreException.NewerObject("20000000-0000-4000-8000-000000000001", 3u, 2u)),
        )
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

        // The relay down: the sync answers, with the group among what did not go, as out of reach. That is the
        // offline state, not an error: what the phone holds stays on the screen and the write waits.
        world.server.setOutageOf(ServerPart.RELAY, true)
        appB.post("while the relay was down")
        assertTrue(appB.state.value.offline)
        assertNull(appB.state.value.syncError)
        assertNull(appB.state.value.notice)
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

    @Test
    fun `F36 files - a reference says what the file is called and what it is, and a viewer attaches nothing`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val codec = ImageIoCodec()
        val appA = AppModel(a.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, images = codec).also { it.start() }
        val appB = AppModel(b.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, images = codec).also { it.start() }
        for (app in listOf(appA, appB)) app.open(Screen.Group(g))
        val image = ImageIoCodec.fixedImage(640, 480)

        // A resized photo is a JPEG under the picked file's name; a name that came as a path keeps its last part only.
        appA.post("named", listOf(Picked(image, "/storage/emulated/0/DCIM/Camera/IMG 7.png", "image/png"), Picked(image), Picked(image, "odd", "image/\u00e9")))
        assertNull(appA.state.value.notice)
        appB.refresh()
        val photos = appB.state.value.group!!.posts.single().photos
        assertEquals(listOf("IMG 7.jpg" to "image/jpeg", "photo.jpg" to "image/jpeg", "odd.jpg" to "image/jpeg"), photos.map { it.full!!.name to it.full!!.mediaType })

        // The original is the file as picked: its own name, and its kind when that is one a reference can carry.
        appA.setGroupUploadQuality(UploadQuality.Original)
        appA.post("as it was", listOf(Picked(image, "scan.png", "image/png"), Picked(image, "strange.bin", "image/\u00e9")))
        assertNull(appA.state.value.notice)
        appB.refresh()
        val originals = appB.state.value.group!!.posts.first().photos
        assertEquals(listOf("scan.png" to "image/png", "strange.bin" to ""), originals.map { it.full!!.name to it.full!!.mediaType })

        // A viewer is refused by the core before anything is kept; promoted again, the same attachment goes.
        appA.setRole(userB, "viewer")
        appB.refresh()
        val post = appB.state.value.group!!.posts.first().id
        appB.addPhotos(post, listOf(Picked(image, "mine.png", "image/png")))
        assertNotNull(appB.state.value.notice)
        appB.dismissNotice()
        assertEquals(2, appB.state.value.group!!.posts.first().photos.size)
        appA.setRole(userB, "member")
        appB.refresh()
        appB.addPhotos(post, listOf(Picked(image, "mine.png", "image/png")))
        assertNull(appB.state.value.notice)
        appA.refresh()
        assertEquals(listOf("scan.png", "strange.bin", "mine.jpg"), appA.state.value.group!!.posts.first().photos.map { it.full!!.name })
    }

    @Test
    fun `F39 one section's objects - a section reads its own types when it is shown, with what is pending and without what is deleted`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        for (app in listOf(appA, appB)) app.open(Screen.Group(g))
        fun groupB() = appB.state.value.group!!

        // A writes into three sections.
        appA.post("a post")
        appA.showSection(Section.Chat)
        appA.sendMessage("a message")
        appA.showSection(Section.Lists)
        appA.createList("a list")

        // B is on the timeline: the sync brought everything, and the timeline's rows are what was read.
        appB.refresh()
        assertEquals(listOf("a post"), groupB().posts.map { it.text })
        assertTrue(groupB().chat.isEmpty())
        assertTrue(groupB().lists.isEmpty())
        // What is new elsewhere is known without reading it: the core counts it.
        assertEquals(setOf(Section.Chat, Section.Lists), groupB().unread.keys)
        // Each section reads its own when shown, and the one left keeps what it had.
        appB.showSection(Section.Chat)
        assertEquals(listOf("a message"), groupB().chat.map { it.text })
        assertEquals(listOf("a post"), groupB().posts.map { it.text })
        appB.showSection(Section.Lists)
        assertEquals(listOf("a list"), groupB().lists.map { it.title })

        // A pending write is listed as pending; a deleted object and what went with it are not listed.
        world.server.setOffline(true)
        appB.createList("written offline")
        assertEquals(listOf("a list" to false, "written offline" to true), groupB().lists.map { it.title to it.pending })
        world.server.setOffline(false)
        appA.showSection(Section.Timeline)
        val post = appA.state.value.group!!.posts.single().id
        appA.comment(post, "under the post")
        appA.deletePost(post)
        appB.showSection(Section.Timeline)
        appB.refresh()
        assertTrue(groupB().posts.isEmpty())
        assertEquals(emptyList<String>(), b.core.listObjectsOf(g, listOf("Post", "Comment"), null).map { it.id })
        // The same on both phones.
        for (app in listOf(appA, appB)) app.showSection(Section.Lists)
        appA.refresh()
        assertEquals(appA.state.value.group!!.lists.map { it.title }, groupB().lists.map { it.title })
        assertTrue(groupB().lists.none { it.pending })
    }

    @Test
    fun `F51 subgroup trust is parent trust - a member added to a subgroup reads it with nobody approving, and a new device is paired into both`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Family")
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        appA.open(Screen.Group(g))
        appA.saveProfile("Anna", null)
        appB.open(Screen.Group(g))
        appB.saveProfile("Bob", null)
        appA.refresh()

        // A makes a subgroup and adds B from the parent's members: no invite, no request, no approval.
        appA.createGroup("Surprise", parent = g)
        val sub = appA.state.value.groups.first { it.name == "Surprise" }.view.id
        appA.open(Screen.Group(sub))
        appA.showPage(GroupPage.Members)
        assertEquals(listOf("Bob"), appA.state.value.group!!.addable.map { it.name })
        appA.addMember(userB)
        assertNull(appA.state.value.notice)
        assertTrue(appA.state.value.group!!.addable.isEmpty())
        appA.showPage(GroupPage.Sections)
        appA.post("only for the two of us")
        appB.refresh()
        assertTrue(appA.state.value.pending.isEmpty())
        val row = appB.state.value.groups.first { it.view.id == sub }
        assertTrue(row.view.holdsKeys)
        assertEquals(1, row.depth)
        appB.open(Screen.Group(sub))
        assertEquals(listOf("only for the two of us"), appB.state.value.group!!.posts.map { it.text })

        // B's second phone asks for both, and each waits for a person: no sync answers a request. The parent's
        // has nothing a tap could seal its keys under, the subgroup's has the parent's key; scanning the phone's
        // square pairs it into both at once.
        val b2 = world.phone(userB)
        b2.core.sync()
        appA.refresh()
        val asked = appA.state.value.pending.filter { it.request.deviceId == b2.core.deviceId() }
        assertEquals(listOf("Bob"), asked.map { it.name }.distinct())
        assertEquals(setOf(g to true, sub to false), asked.map { it.request.groupId to it.request.needsPairing }.toSet())
        appA.approvePairing(b2.core.pairingCode())
        b2.core.sync()
        appA.refresh()
        b2.core.sync()
        assertTrue(appA.state.value.pending.isEmpty())
        val appB2 = app(b2)
        assertTrue(appB2.state.value.groups.filter { it.view.id == g || it.view.id == sub }.all { it.view.holdsKeys })
        appB2.open(Screen.Group(sub))
        assertEquals(listOf("only for the two of us"), appB2.state.value.group!!.posts.map { it.text })
    }

    @Test
    fun `F53 rotation after a member is gone - nobody taps anything, and who stays reads what is written after`() = runBlocking {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val c = world.phone(userC)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        addMember(a, c, g)
        val appA = app(a)
        val appB = app(b)
        val appC = app(c)
        for (app in listOf(appA, appB, appC)) app.open(Screen.Group(g))
        appA.post("before")
        appB.refresh()
        appC.refresh()

        // C leaves from the members page. No screen of anyone rotates anything.
        appC.showPage(GroupPage.Members)
        appC.leaveGroup()
        assertTrue(appC.state.value.groups.none { it.view.id == g })
        // The next of the two to sync makes the next key by itself, once; the other receives it.
        val first = a.core.sync()
        assertEquals(listOf(g), first.keysRotated)
        val second = b.core.sync()
        assertTrue(second.keysRotated.isEmpty())
        assertTrue(second.toString(), second.keysReceived.contains(g))
        assertTrue(a.core.sync().keysRotated.isEmpty())
        // What is written after is read by who stayed.
        appA.post("after C left")
        appB.refresh()
        assertEquals(listOf("after C left", "before"), appB.state.value.group!!.posts.map { it.text })
        assertNull(appA.state.value.notice)
        assertNull(appB.state.value.notice)

        // An admin removing a member rotates on the spot, and the sync after it does not rotate again.
        appA.showPage(GroupPage.Members)
        appA.removeMember(userB)
        assertNull(appA.state.value.notice)
        assertEquals(listOf(userA), appA.state.value.group!!.members.map { it.userId })
        assertTrue(a.core.sync().keysRotated.isEmpty())
    }

    @Test
    fun `F54 the general pool - two phones need it before either synced and there is one pool after`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        for (app in listOf(appA, appB)) {
            app.open(Screen.Group(g))
            app.showSection(Section.Money)
        }
        // The section offers the general pool before anybody wrote it.
        val general = appA.state.value.group!!.pools.single()
        assertTrue(general.general)
        assertFalse(general.created)
        assertEquals(general.id, a.core.generalPoolId(g))

        // Each adds an expense to it with no network: each phone has the core make the pool.
        world.server.setOffline(true)
        val day = LocalDate.of(2026, 11, 6)
        appA.saveExpense(general.id, null, ExpenseForm("bread", 300, "EUR", userA, listOf(userA to 0L, userB to 0L), date = day))
        appB.saveExpense(general.id, null, ExpenseForm("milk", 200, "EUR", userB, listOf(userA to 0L, userB to 0L), date = day))
        world.server.setOffline(false)
        appA.refresh()
        appB.refresh()
        appA.refresh()

        // One pool, under the one title, with both expenses, and nothing waiting.
        for (app in listOf(appA, appB)) {
            val pools = app.state.value.group!!.pools
            assertEquals(listOf(Triple(general.id, "General", true)), pools.map { Triple(it.id, it.title, it.created) })
            assertEquals(setOf("bread", "milk"), pools.single().expenses.map { it.description }.toSet())
            assertFalse(pools.single().pending)
            assertTrue(pools.single().expenses.none { it.pending })
        }
        assertEquals(1, b.core.listObjectsOf(g, listOf("ExpensePool"), null).size)
    }
}
