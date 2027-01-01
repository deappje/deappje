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
import com.deappje.android.model.SignInStep
import com.deappje.android.model.Stage
import com.deappje.android.model.approvePairing
import com.deappje.android.model.deletePost
import com.deappje.android.model.editPost
import com.deappje.android.model.post
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.GroupView
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.ServerPart
import uniffi.deappje_core.SyncFailure
import uniffi.deappje_core.SyncFailureKind

/**
 * Feature suite, "Screens" (docs/01-deappje/03-testing.md): each screen's
 * state holder, the [AppModel] the Compose screens draw and call, over a
 * real core on the in-memory server. Compose itself is not rendered here
 * (android/README.md, "Tests"): a screen holds no logic of its own, it shows
 * the model's rows and turns a tap into one of the model's calls.
 */
class ScreensFeatureTest : HostCoreTest() {
    private val world = World(16)

    @Test
    fun `F60 sign-in shows the one button and, signed in, the groups list`() = runBlocking {
        // Signed out: the sign-in screen, which is one button.
        val nobody = app(world.anonymous())
        assertEquals(Stage.SignIn, nobody.state.value.stage)
        assertFalse(nobody.state.value.signedIn)
        assertTrue(nobody.state.value.groups.isEmpty())
        assertTrue(Regex("^[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4}$").matches(nobody.state.value.fingerprint))

        // Signed in: the groups list.
        val (userA) = world.users()
        val a = world.phone(userA)
        val g1 = newGroup(a, "Family")
        val g2 = newGroup(a, "Friends")
        val signedIn = app(a)
        val state = signedIn.state.value
        assertEquals(Stage.SignedIn, state.stage)
        assertEquals(Screen.Groups, state.screen)
        assertEquals("$userA@example", state.email)
        assertEquals(userA, state.userId)
        assertEquals(setOf(g1 to "Family", g2 to "Friends"), state.groups.map { it.view.id to it.name }.toSet())
        assertTrue(state.groups.none { it.waiting })
        assertNull(state.notice)

        // A session the server no longer knows is the sign-in again, said once, not an error at every sync.
        a.core.setSessionToken("a token the server never gave")
        signedIn.refresh()
        assertEquals(Stage.SignIn, signedIn.state.value.stage)
        assertTrue(signedIn.state.value.groups.isEmpty())
        assertTrue(signedIn.state.value.notice, signedIn.state.value.notice!!.startsWith("Your session has ended."))
        assertEquals(state.fingerprint, signedIn.state.value.fingerprint)
        signedIn.dismissNotice()
        signedIn.refresh()
        assertNull(signedIn.state.value.notice)
    }

    @Test
    fun `F60 the sign-in service out of reach - said as such with a way to try again, never as a failed login`() = runBlocking {
        // Starting the sign-in: nothing about the account is decided, so nothing is said to have failed.
        val nobody = app(world.anonymous())
        world.server.setOutageOf(ServerPart.KRATOS, true)
        assertNull(nobody.signIn())
        assertEquals(SignInStep.Start, nobody.state.value.signInUnreachable)
        assertNull(nobody.state.value.notice)
        // The phone's own network gone is the same.
        world.server.setOutageOf(ServerPart.KRATOS, false)
        world.server.setOffline(true)
        assertNull(nobody.retrySignIn())
        assertEquals(SignInStep.Start, nobody.state.value.signInUnreachable)
        assertNull(nobody.state.value.notice)
        // Reached, the service answers for itself, and the offer to try again goes. (The model server has no
        // sign-in flow, so its answer is a failed sign-in, worded as one.)
        world.server.setOffline(false)
        assertNull(nobody.retrySignIn())
        assertNull(nobody.state.value.signInUnreachable)
        assertTrue(nobody.state.value.notice, nobody.state.value.notice!!.startsWith("Sign-in failed"))

        // A session the sign-in service never answered for, asked at the start while it is out of reach: the
        // sign-in screen says so and asks again when told to, and then the phone is in.
        val (userA) = world.users()
        val fresh = world.fresh(userA)
        world.server.setOutageOf(ServerPart.KRATOS, true)
        val cold = app(fresh)
        assertEquals(Stage.SignIn, cold.state.value.stage)
        assertEquals(SignInStep.Restore, cold.state.value.signInUnreachable)
        assertNull(cold.state.value.notice)
        world.server.setOutageOf(ServerPart.KRATOS, false)
        cold.retrySignIn()
        assertEquals(Stage.SignedIn, cold.state.value.stage)
        assertEquals(userA, cold.state.value.userId)
        assertNull(cold.state.value.signInUnreachable)
    }

    @Test
    fun `F60 a session refused while the sign-in service is out of reach - the phone stays signed in on what it holds until the service says the session is over`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Kept")
        val appA = app(a)
        appA.open(Screen.Group(g))
        appA.post("before the session ended")

        // The server ends the session; the sync is refused, and the sign-in service, asked about it, cannot be
        // reached. Nobody can say the session ended: what the phone holds stays, offline, and nothing is said.
        world.server.signOut(a.secrets.getSecret("session_token")!!)
        world.server.setOutageOf(ServerPart.KRATOS, true)
        appA.refresh()
        assertEquals(Stage.SignedIn, appA.state.value.stage)
        assertTrue(appA.state.value.offline)
        assertNull(appA.state.value.notice)
        assertEquals(listOf("Kept"), appA.state.value.groups.map { it.name })
        assertEquals(listOf("before the session ended"), appA.state.value.group!!.posts.map { it.text })

        // At the next sync the service answers: the session is over, said once, and the sign-in is back.
        world.server.setOutageOf(ServerPart.KRATOS, false)
        appA.refresh()
        assertEquals(Stage.SignIn, appA.state.value.stage)
        assertTrue(appA.state.value.notice, appA.state.value.notice!!.startsWith("Your session has ended."))
    }

    @Test
    fun `F61 groups - create shows the new group, join by link shows the group without keys and the waiting state`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val appA = app(a)
        assertTrue(appA.state.value.groups.isEmpty())
        appA.createGroup("Hiking")
        val rows = appA.state.value.groups
        assertEquals(listOf("Hiking"), rows.map { it.name })
        val g = rows[0].view.id
        assertEquals(GroupView(g, null, true, "holder", "admin"), rows[0].view)
        assertFalse(rows[0].waiting)
        assertSame(profile("Hiking"), a.core.readObject(g, a.core.groupProfileId(g))?.body)
        assertFalse(appA.state.value.busy)

        // B pastes the link: the group is there, without keys, waiting.
        val link = invite(a, g)
        val appB = app(b)
        assertTrue(appB.state.value.groups.isEmpty())
        appB.join(link)
        val joined = appB.state.value.groups
        assertEquals(1, joined.size)
        assertEquals(GroupView(g, null, false, "new", "member"), joined[0].view)
        assertTrue(joined[0].waiting)
        assertNull(joined[0].name)
        assertTrue(appB.state.value.notice!!.contains(b.core.fingerprint()))
        assertEquals(1, a.core.pendingKeyRequests().count { it.groupId == g })

        // Not a link at all: said, and nothing joined.
        appB.dismissNotice()
        appB.join("https://example.com/nothing")
        assertEquals("That is not an invite link.", appB.state.value.notice)
        assertEquals(1, appB.state.value.groups.size)

        // A link the phone was asked to open before anyone signed in is joined right after the sign-in.
        val (userC) = world.users()
        val c = world.phone(userC)
        val appC = AppModel(c.core, ORIGIN, "test", "software X25519")
        appC.openLink(invite(a, g))
        assertTrue(appC.state.value.groups.isEmpty())
        assertEquals("Sign in to join the group this link invites you to.", appC.state.value.notice)
        appC.start()
        assertEquals(listOf(g to true), appC.state.value.groups.map { it.view.id to it.waiting })
        assertEquals(2, a.core.pendingKeyRequests().count { it.groupId == g })
    }

    @Test
    fun `F62 approvals - a pending request shows the fingerprint and whether the invite vouches for it, approving removes it`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        b.core.join(invite(a, g))
        val appA = app(a)
        appA.open(Screen.Approvals)
        assertEquals(Screen.Approvals, appA.state.value.screen)
        val row = appA.state.value.pending.single()
        assertEquals(b.core.fingerprint(), row.request.fingerprint)
        assertEquals("android", row.request.platform)
        assertEquals(userB, row.request.userId)
        assertEquals(true, row.request.inviteVerified)
        assertEquals("Us", row.groupName)

        appA.approve(row.request.requestId)
        assertTrue(appA.state.value.pending.isEmpty())
        assertTrue(a.core.pendingKeyRequests().none { it.groupId == g })
        assertEquals(listOf(g), b.core.sync().keysReceived)

        // A device of one's own came through no invite: it is listed with its code, so the person knows which
        // device asks, and a tap is told to scan it; its pairing code approves it.
        val a2 = world.phone(userA)
        a2.core.sync()
        appA.refresh()
        val own = appA.state.value.pending.single()
        assertEquals(a2.core.fingerprint(), own.request.fingerprint)
        assertEquals(userA, own.request.userId)
        assertNull(own.request.inviteVerified)
        assertTrue(own.request.needsPairing)
        appA.approve(own.request.requestId)
        assertTrue(appA.state.value.notice, appA.state.value.notice!!.startsWith("Nothing is shared with that device"))
        assertEquals(1, appA.state.value.pending.size)
        assertTrue(a2.core.sync().keysReceived.isEmpty())
        appA.approvePairing(a2.core.pairingCode())
        assertTrue(appA.state.value.pending.isEmpty())
        assertEquals(listOf(g), a2.core.sync().keysReceived)
    }

    @Test
    fun `F63 timeline - posts newest first, compose adds one, edit and delete on own posts only`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val first = post(a, g, "first, by A")
        syncAll(a, b)
        post(b, g, "second, by B")
        syncAll(b, a)

        val appA = app(a)
        appA.open(Screen.Group(g))
        fun group() = appA.state.value.group!!
        fun texts() = group().posts.map { it.text }
        assertEquals("Us", group().name)
        assertEquals(listOf("second, by B", "first, by A"), texts())
        // Edit and delete are offered on one's own only.
        assertEquals(listOf(false, true), group().posts.map { it.own })

        // Compose: the post is at the top, and sent.
        appA.post("  third, by A ")
        assertEquals(listOf("third, by A", "second, by B", "first, by A"), texts())
        assertTrue(group().posts.none { it.pending })
        assertEquals(3, ofType<ObjectBody.Post>(a, g).size)
        b.core.sync()
        assertEquals(listOf("first, by A", "second, by B", "third, by A"), ofType<ObjectBody.Post>(b, g).map { (it.body as ObjectBody.Post).v1.text }.sorted())

        // Edit one's own.
        appA.editPost(first, "first, by A, edited")
        assertEquals(listOf("third, by A", "second, by B", "first, by A, edited"), texts())
        assertTrue(group().posts.last().edited)
        assertFalse(group().posts.first().edited)
        b.core.sync()
        assertEquals("first, by A, edited", body<ObjectBody.Post>(b.core.readObject(g, first)).v1.text)

        // Another member's post is not the reader's to edit: the core says so.
        val theirs = group().posts.first { !it.own }
        appA.editPost(theirs.id, "A's words")
        assertTrue(appA.state.value.notice, appA.state.value.notice!!.contains("only its author"))
        assertEquals("second, by B", group().posts.first { it.id == theirs.id }.text)

        // Delete one's own.
        appA.deletePost(group().posts.first().id)
        assertEquals(listOf("second, by B", "first, by A, edited"), texts())
        assertEquals(2, ofType<ObjectBody.Post>(a, g).size)
        b.core.sync()
        assertEquals(2, ofType<ObjectBody.Post>(b, g).size)
    }

    @Test
    fun `F64 sync indicator - an outage shows the offline state and clears when the server is back`() = runBlocking {
        val (userA) = world.users()
        val a = world.phone(userA)
        val g = newGroup(a, "Flaky")
        val appA = app(a)
        assertEquals(listOf("Flaky"), appA.state.value.groups.map { it.name })
        assertFalse(appA.state.value.offline)
        assertNull(appA.state.value.syncError)

        world.server.setOutage(true)
        appA.refresh()
        assertTrue(appA.state.value.offline)
        assertEquals("The server cannot be reached.", appA.state.value.syncError)
        // What the phone holds stays on the screen, and no error is thrown at the person.
        assertEquals(listOf("Flaky"), appA.state.value.groups.map { it.name })
        assertNull(appA.state.value.notice)
        // A post written meanwhile shows as sending.
        appA.open(Screen.Group(g))
        appA.post("written offline")
        assertEquals(listOf(true), appA.state.value.group!!.posts.map { it.pending })
        assertTrue(appA.state.value.offline)

        world.server.setOutage(false)
        appA.refresh()
        assertFalse(appA.state.value.offline)
        assertNull(appA.state.value.syncError)
        assertEquals(listOf(false), appA.state.value.group!!.posts.map { it.pending })

        // The phone's own network gone (no request answered at all) is the same state.
        world.server.setOffline(true)
        appA.post("in airplane mode")
        assertTrue(appA.state.value.offline)
        assertNull(appA.state.value.notice)
        assertEquals(listOf(true, false), appA.state.value.group!!.posts.map { it.pending })

        // F52: an app started without a network opens on what the phone holds, as who last signed in,
        // and says that what it shows is not fresh. Nothing waits for the server.
        val cold = AppModel(world.reopened(a).core, ORIGIN, "test", "software X25519")
        cold.start()
        assertEquals(Stage.SignedIn, cold.state.value.stage)
        assertEquals(userA, cold.state.value.userId)
        assertTrue(cold.state.value.offline)
        assertNull(cold.state.value.notice)
        // F19: the groups as last heard, with the caller's role, and the group's rows from the store.
        assertEquals(listOf(Triple(g, "Flaky", "admin")), cold.state.value.groups.map { Triple(it.view.id, it.name, it.view.role) })
        cold.open(Screen.Group(g))
        assertEquals(listOf("in airplane mode", "written offline"), cold.state.value.group!!.posts.map { it.text })
        assertTrue(cold.state.value.group!!.canWrite)
        // A write made offline goes into the outbox and shows as sending.
        cold.post("from the cold start")
        assertEquals(listOf(true, true, false), cold.state.value.group!!.posts.map { it.pending })
        // Back online the same app is fresh again and everything lands.
        world.server.setOffline(false)
        cold.refresh()
        assertFalse(cold.state.value.offline)
        assertNull(cold.state.value.syncError)
        assertTrue(cold.state.value.group!!.posts.none { it.pending })
        assertEquals(3, cold.state.value.group!!.posts.size)
    }

    @Test
    fun `F64 what a sync could not do, in words - each kind said plainly, a part of the server out of reach as the offline state`() {
        val g = "20000000-0000-4000-8000-000000000001"
        fun said(kind: SyncFailureKind, name: String? = "Family") = AppModel.describe(SyncFailure(g, kind), name)
        // Out of reach is no error: the indicator says offline instead (F18 has it on the screen).
        assertNull(said(SyncFailureKind.Unreachable))
        assertEquals("The server ran into a problem with Family; the app tries again by itself.", said(SyncFailureKind.ServerFailed("panic in handler")))
        assertEquals(
            "The server refused this phone in Family: not a member of this group.",
            said(SyncFailureKind.Refused("permission_denied", "not a member of this group")),
        )
        assertEquals("This phone has no key for Family yet; a member's phone sends it once this one is approved.", said(SyncFailureKind.NoKey))
        assertEquals("Syncing Family did not work: the value did not open.", said(SyncFailureKind.Other("the value did not open.")))
        // A group the phone has no name for yet, and a failure that is no group's.
        assertEquals("The server ran into a problem with a group; the app tries again by itself.", said(SyncFailureKind.ServerFailed("x"), null))
        assertEquals("The server ran into a problem; the app tries again by itself.", AppModel.describe(SyncFailure(null, SyncFailureKind.ServerFailed("x")), null))
    }
}
