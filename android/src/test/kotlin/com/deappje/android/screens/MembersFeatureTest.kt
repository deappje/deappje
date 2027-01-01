package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.model.GroupPage
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.Stage
import com.deappje.android.model.back
import com.deappje.android.model.comment
import com.deappje.android.model.createInvite
import com.deappje.android.model.leaveGroup
import com.deappje.android.model.post
import com.deappje.android.model.removeMember
import com.deappje.android.model.saveGroupSettings
import com.deappje.android.model.saveProfile
import com.deappje.android.model.sendMessage
import com.deappje.android.model.setRole
import com.deappje.android.model.showPage
import com.deappje.android.model.showSection
import com.deappje.android.newGroup
import com.deappje.android.post
import com.google.zxing.qrcode.decoder.Decoder
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.Birthday
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.GroupKind
import uniffi.deappje_core.ObjectBody

/** Feature suite, "Screens": the pages beside a group's sections, and the device's own page. */
class MembersFeatureTest : HostCoreTest() {
    private val world = World(25)

    @Test
    fun `F85 members - the members with roles, an admin changes a role and removes a member after which the keys are rotated, a member edits only their own profile, leaving removes the group from the list`() = runBlocking {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val c = world.phone(userC)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        addMember(a, c, g)
        val (appA, appB, appC) = Triple(app(a), app(b), app(c))
        for (app in listOf(appA, appB, appC)) {
            app.open(Screen.Group(g))
            app.showPage(GroupPage.Members)
        }
        fun members(of: com.deappje.android.model.AppModel) = of.state.value.group!!.members

        // The members with their roles, in the order they joined; the reader's own row is marked.
        assertEquals(GroupPage.Members, appA.state.value.group!!.page)
        assertEquals(listOf(userA to "admin", userB to "member", userC to "member"), members(appA).map { it.userId to it.role })
        assertEquals(listOf(true, false, false), members(appA).map { it.me })
        assertEquals(listOf(false, true, false), members(appB).map { it.me })
        assertTrue(appA.state.value.group!!.isAdmin)
        assertFalse(appB.state.value.group!!.isAdmin)
        // Until a member says who they are, the start of their id stands for them.
        assertEquals(userB.take(8), members(appA)[1].name)

        // A member edits only their own profile: the name they go by and their birthday.
        appB.saveProfile(" Bob ", Birthday(5u, 17u, null))
        assertEquals("Bob", members(appB)[1].name)
        assertEquals(Birthday(5u, 17u, null), members(appB)[1].birthday)
        appA.refresh()
        assertEquals(listOf(userA.take(8), "Bob", userC.take(8)), members(appA).map { it.name })
        // Saving again edits the one profile; nobody else's can be written (the core refuses it).
        appB.saveProfile("Bobby", Birthday(5u, 17u, 1990u))
        appA.refresh()
        assertEquals("Bobby", members(appA)[1].name)
        val profiles = a.core.listObjects(g).filter { it.body is ObjectBody.MemberProfile }
        assertEquals(listOf(userB), profiles.map { it.author })
        val refused = runCatching { a.core.editObject(g, profiles[0].id, profiles[0].body) }.exceptionOrNull()
        assertTrue(refused is CoreException.Forbidden)

        // An admin changes a role; the member's phone knows its new role after its sync.
        appA.setRole(userB, "admin")
        assertEquals("admin", members(appA)[1].role)
        appB.refresh()
        assertTrue(appB.state.value.group!!.isAdmin)
        // A member who is no admin is refused by the server.
        appC.setRole(userC, "admin")
        assertTrue(appC.state.value.notice, appC.state.value.notice!!.contains("permission_denied"))
        assertEquals("member", members(appA)[2].role)

        // An admin removes a member, after which the keys are rotated.
        assertEquals(listOf("k/$g/1"), a.storage.keys("k/$g/"))
        appA.removeMember(userC)
        assertEquals(listOf(userA, userB), members(appA).map { it.userId })
        assertEquals(listOf("k/$g/1", "k/$g/2"), a.storage.keys("k/$g/"))
        // What is written from now on is not C's to read; C's app has no such group any more and is back at its groups.
        val after = post(a, g, "after")
        a.core.sync()
        appC.refresh()
        assertEquals(Screen.Groups, appC.state.value.screen)
        assertNull(appC.state.value.group)
        assertTrue(appC.state.value.groups.isEmpty())
        assertNull(c.core.readObject(g, after))
        // B gets the new key and reads on.
        appB.refresh()
        assertEquals(listOf("k/$g/1", "k/$g/2"), b.storage.keys("k/$g/"))
        assertNotNull(b.core.readObject(g, after))

        // Leaving removes the group from the list, and the member from the others' page.
        appB.leaveGroup()
        assertEquals(Screen.Groups, appB.state.value.screen)
        assertNull(appB.state.value.group)
        assertTrue(appB.state.value.groups.isEmpty())
        assertTrue(b.storage.keys("k/$g/").isEmpty())
        appA.refresh()
        assertEquals(listOf(userA), members(appA).map { it.userId })
        // Back from the members page is the group's sections, then the groups.
        appA.back()
        assertEquals(GroupPage.Sections, appA.state.value.group!!.page)
        appA.back()
        assertEquals(Screen.Groups, appA.state.value.screen)
    }

    @Test
    fun `F85 roles on the screens - a viewer is offered no write, edit and delete are on one's own only, an invite is an admin's`() = runBlocking {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val c = world.phone(userC)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        addMember(a, c, g, "viewer")
        val (appA, appB, appC) = Triple(app(a), app(b), app(c))
        for (app in listOf(appA, appB, appC)) app.open(Screen.Group(g))
        fun group(of: com.deappje.android.model.AppModel) = of.state.value.group!!

        // B, a member, writes a post, a comment under A's post and a message.
        appA.post("A's post")
        appB.refresh()
        appB.post("B's post")
        appB.comment(group(appB).posts.first { !it.own }.id, "B's comment")
        appB.sendMessage("B's message")
        appA.refresh()
        appC.refresh()

        // Edit and delete are offered on one's own posts, comments and messages only. (A section's rows are read when it is shown.)
        fun offered(of: com.deappje.android.model.AppModel) = runBlocking {
            of.showSection(Section.Chat)
            val chat = group(of).chat.map { it.text to it.editable }
            of.showSection(Section.Timeline)
            Triple(group(of).posts.map { it.text to it.editable }, group(of).posts.flatMap { it.comments }.map { it.text to it.editable }, chat)
        }
        assertEquals(Triple(listOf("B's post" to false, "A's post" to true), listOf("B's comment" to false), listOf("B's message" to false)), offered(appA))
        assertEquals(Triple(listOf("B's post" to true, "A's post" to false), listOf("B's comment" to true), listOf("B's message" to true)), offered(appB))

        // A viewer is offered no write at all; an invite is an admin's to make.
        assertEquals(listOf(true, true, false), listOf(appA, appB, appC).map { group(it).canWrite })
        assertEquals(listOf(true, false, false), listOf(appA, appB, appC).map { group(it).canInvite })
        assertEquals(Triple(listOf("B's post" to false, "A's post" to false), listOf("B's comment" to false), listOf("B's message" to false)), offered(appC))

        // Made a viewer, B is offered nothing on what B wrote either; made a member again, it is back.
        appA.setRole(userB, "viewer")
        appB.refresh()
        assertFalse(group(appB).canWrite)
        assertEquals(listOf(true, false), group(appB).posts.map { it.own })
        assertTrue(offered(appB).toList().flatten().none { it.second })
        appA.setRole(userB, "member")
        appB.refresh()
        assertEquals(Triple(listOf("B's post" to true, "A's post" to false), listOf("B's comment" to true), listOf("B's message" to true)), offered(appB))
    }

    @Test
    fun `F86 invite - creating an invite shows the link and a QR that decodes to it`() = runBlocking {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val c = world.phone(userC)
        val g = newGroup(a, "Us")
        val appA = app(a)
        appA.open(Screen.Group(g))
        appA.showPage(GroupPage.Invite)
        assertNull(appA.state.value.group!!.invite)

        // Role, expiry and uses go into the invite; out comes the link.
        val before = System.currentTimeMillis()
        appA.createInvite("viewer", validHours = 48, maxUses = 1)
        val invite = appA.state.value.group!!.invite!!
        assertTrue(invite.link, Regex("^" + Regex.escape(ORIGIN) + "/join/[a-z0-9]+#[a-z0-9]+$").matches(invite.link))
        assertEquals("viewer" to 1, invite.role to invite.maxUses)
        assertTrue(invite.expiresAtMs >= before + 48 * 3_600_000L)

        // The QR says exactly the link: a scanner reads it back.
        val decoded = Decoder().decode(invite.qr.rows())
        assertEquals(invite.link, decoded.text)
        assertEquals(invite.qr.size, invite.qr.rows().size)

        // The link works: B joins through it as a viewer, and the invite vouches for B's phone.
        val joined = b.core.join(invite.link)
        assertEquals(g, joined.groupId)
        appA.refresh()
        val request = appA.state.value.pending.single()
        assertEquals(b.core.fingerprint(), request.request.fingerprint)
        assertEquals(true, request.request.inviteVerified)
        assertEquals("viewer", b.core.listGroups().single().role)
        // It was for one: a second joiner is turned away by the server.
        assertTrue(runCatching { c.core.join(invite.link) }.exceptionOrNull() is CoreException.Api)

        // An invite with no end and no limit; each has its own link.
        appA.createInvite()
        val open = appA.state.value.group!!.invite!!
        assertEquals(Triple("member", 0L, 0), Triple(open.role, open.expiresAtMs, open.maxUses))
        assertTrue(open.link != invite.link)
        assertEquals(open.link, Decoder().decode(open.qr.rows()).text)
        assertEquals(g, c.core.join(open.link).groupId)
    }

    @Test
    fun `F87 settings - editing the group's name and retention shows after a sync on the other device, the device page shows the fingerprint, sign out returns to sign-in`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g, "admin")
        val appA = app(a)
        val appB = app(b)
        for (app in listOf(appA, appB)) {
            app.open(Screen.Group(g))
            app.showPage(GroupPage.Settings)
        }
        fun settings(of: com.deappje.android.model.AppModel) = of.state.value.group!!.settings!!

        // The settings page opens with what the profile has; an unset retention is 12 months.
        assertEquals(listOf("Us", "", 12, GroupKind.GROUP), listOf(settings(appA).name, settings(appA).description, settings(appA).retentionMonths, settings(appA).kind))

        // Editing the name and the retention shows after a sync on the other device.
        appA.saveGroupSettings(" Us two ", "the two of us", 6, GroupKind.GROUP)
        assertEquals("Us two", appA.state.value.group!!.name)
        assertEquals("Us two", appA.state.value.groups.single().name)
        appB.refresh()
        assertEquals("Us two", appB.state.value.group!!.name)
        assertEquals(listOf("Us two", "the two of us", 6), listOf(settings(appB).name, settings(appB).description, settings(appB).retentionMonths))
        assertEquals("Us two", appB.state.value.groups.single().name)
        // Messages kept for good is a retention of 0; the other admin's change of another field is kept beside it.
        appB.saveGroupSettings("Us two", "the two of us", 0, GroupKind.GROUP)
        appA.refresh()
        assertEquals(0, settings(appA).retentionMonths)
        // A group needs a name: the core says so and nothing changes.
        appA.saveGroupSettings(" ", "", 0, GroupKind.GROUP)
        assertEquals("the group needs a name", appA.state.value.notice)
        assertEquals("Us two", settings(appA).name)

        // The device page: this phone's code, id and key, as the core gives them.
        appA.open(Screen.ThisDevice)
        val state = appA.state.value
        assertEquals(Screen.ThisDevice, state.screen)
        assertEquals(a.core.fingerprint(), state.fingerprint)
        assertEquals(a.core.deviceId(), state.deviceId)
        assertEquals("software X25519", state.deviceKeyBackend)
        assertEquals("$userA@example", state.email)
        // The page's QR says the core's pairing code, and nothing of the shell's making.
        assertEquals(a.core.pairingCode(), state.pairingCode)
        assertTrue(state.pairingCode, Regex("^deappje://pair/${state.deviceId}/[0-9a-f]{64}/[0-9a-f]{64}$").matches(state.pairingCode))
        assertEquals(state.pairingCode, Decoder().decode(state.pairingQr!!.rows()).text)

        // Sign out returns to sign-in; the device stays the device.
        appA.logout()
        assertEquals(Stage.SignIn, appA.state.value.stage)
        assertEquals(Screen.Groups, appA.state.value.screen)
        assertTrue(appA.state.value.groups.isEmpty())
        assertNull(appA.state.value.group)
        assertEquals(state.fingerprint, appA.state.value.fingerprint)
        assertNull(a.core.restoreSession())
    }
}
