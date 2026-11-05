package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.body
import com.deappje.android.model.Screen
import com.deappje.android.model.comment
import com.deappje.android.model.deleteComment
import com.deappje.android.model.editComment
import com.deappje.android.model.react
import com.deappje.android.model.unreact
import com.deappje.android.newGroup
import com.deappje.android.ofType
import com.deappje.android.post
import com.deappje.android.syncAll
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Photo
import uniffi.deappje_core.ReactionCount

/** Feature suite, "Screens": the timeline with what hangs under a post. */
class TimelineFeatureTest : HostCoreTest() {
    private val world = World(19)

    @Test
    fun `F66 timeline, rich - a post with a photo shows the thumbnail, a comment and a reaction show under it, another member's post offers no edit or delete`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        // B posts with a photo; A posts too.
        val theirs = post(b, g, "from the beach")
        val thumbnail = ByteArray(200) { (it % 251).toByte() }
        val photo = b.core.createObject(g, theirs, ObjectBody.Photo(Photo(640u, 480u, null, "the beach", thumbnail, null)))
        syncAll(b)
        val mine = post(a, g, "at home")
        syncAll(a)

        val appA = app(a)
        appA.open(Screen.Group(g))
        fun rows() = appA.state.value.group!!.posts
        fun row(id: String) = rows().first { it.id == id }
        assertEquals(listOf(mine, theirs), rows().map { it.id })

        // The post with a photo shows the thumbnail.
        val shown = row(theirs).photos.single()
        assertEquals(photo, shown.id)
        assertArrayEquals(thumbnail, shown.thumbnail)
        assertEquals("the beach", shown.caption)
        assertEquals(640 to 480, shown.width to shown.height)
        assertTrue(row(mine).photos.isEmpty())

        // Another member's post offers no edit or delete; one's own does.
        assertEquals(false, row(theirs).own)
        assertEquals(true, row(mine).own)

        // A comment and a reaction show under it, here and on B's phone.
        appA.comment(theirs, " lovely ")
        appA.react(theirs, "👍")
        assertEquals(listOf("lovely"), row(theirs).comments.map { it.text })
        assertTrue(row(theirs).comments[0].own)
        assertEquals(listOf(ReactionCount("👍", 1u, true)), row(theirs).reactions)
        val appB = app(b)
        appB.open(Screen.Group(g))
        fun theirRow() = appB.state.value.group!!.posts.first { it.id == theirs }
        assertEquals(listOf("lovely" to false), theirRow().comments.map { it.text to it.own })
        assertEquals(listOf(ReactionCount("👍", 1u, false)), theirRow().reactions)

        // One reaction a member a target: a second replaces the first; B's is beside it, counted by the core.
        appA.react(theirs, "❤️")
        appB.react(theirs, "😂")
        appA.refresh()
        assertEquals(a.core.timeline(g, emptyList(), 0u, 0u).first { it.objectIds == listOf(theirs) }.reactions, row(theirs).reactions)
        assertEquals(setOf(ReactionCount("❤️", 1u, true), ReactionCount("😂", 1u, false)), row(theirs).reactions.toSet())
        // B takes A's emoji too: two of them now, and the reader's own among them.
        appB.react(theirs, "❤️")
        appA.refresh()
        assertEquals(listOf(ReactionCount("❤️", 2u, true)), row(theirs).reactions)
        appB.react(theirs, "😂")
        appA.refresh()
        assertEquals(2, ofType<ObjectBody.Reaction>(a, g).size)

        // A comment is its author's to edit and delete; the reaction comes off again.
        val commentId = row(theirs).comments[0].id
        appA.editComment(commentId, "lovely!")
        assertEquals(listOf("lovely!" to true), row(theirs).comments.map { it.text to it.edited })
        appB.editComment(commentId, "B's words")
        assertTrue(appB.state.value.notice, appB.state.value.notice!!.contains("only its author"))
        appA.unreact(theirs)
        appA.deleteComment(commentId)
        assertEquals(listOf(ReactionCount("😂", 1u, false)), row(theirs).reactions)
        assertTrue(row(theirs).comments.isEmpty())
        b.core.sync()
        assertEquals("from the beach", body<ObjectBody.Post>(b.core.readObject(g, theirs)).v1.text)
        assertTrue(ofType<ObjectBody.Comment>(b, g).isEmpty())
    }
}
