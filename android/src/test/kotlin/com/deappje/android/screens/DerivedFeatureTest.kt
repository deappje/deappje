package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.Phone
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.model.ActivityRow
import com.deappje.android.model.AppModel
import com.deappje.android.model.PostRow
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.TIMELINE_PAGE
import com.deappje.android.model.comment
import com.deappje.android.model.createAlbum
import com.deappje.android.model.deleteAlbum
import com.deappje.android.model.follow
import com.deappje.android.model.post
import com.deappje.android.model.react
import com.deappje.android.model.saveProfile
import com.deappje.android.model.showMoreTimeline
import com.deappje.android.model.showSection
import com.deappje.android.newGroup
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Photo
import uniffi.deappje_core.Post
import uniffi.deappje_core.ReactionCount
import uniffi.deappje_core.TimelineKind

/**
 * Feature suite, "Derivations" (docs/01-deappje/03-testing.md, F70-F79):
 * what a screen shows that no object holds comes from one call of the core.
 * Each scenario here asserts that the screen's rows are what the call
 * answers, dressed with names and words, and never a number of the shell's.
 */
class DerivedFeatureTest : HostCoreTest() {
    private val world = World(26)

    private class Scene(val a: Phone, val b: Phone, val g: String, val appA: AppModel, val appB: AppModel) {
        fun groupA() = appA.state.value.group!!

        fun groupB() = appB.state.value.group!!
    }

    private suspend fun scene(name: String, section: Section = Section.Timeline): Scene {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, name)
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        for (app in listOf(appA, appB)) {
            app.open(Screen.Group(g))
            app.showSection(section)
        }
        return Scene(a, b, g, appA, appB)
    }

    private fun photo(caption: String = "") = ObjectBody.Photo(Photo(640u, 480u, null, caption, byteArrayOf(1, 2, 3), null))

    @Test
    fun `F70 timeline - posts interleaved with the activity the core folds, each leading to what it is about`() = runBlocking {
        val s = scene("Us")
        s.appB.saveProfile("Bob", null)
        // B makes an album; A posts; B puts a photo, a comment and a reaction under the post.
        s.appB.createAlbum("Summer")
        val album = s.groupB().albums.single().id
        s.appA.refresh()
        s.appA.post("the trip")
        val post = s.groupA().posts.single().id
        s.appB.refresh()
        s.b.core.createObject(s.g, post, photo("us"))
        s.appB.comment(post, "what a day")
        s.appB.react(post, "👍")
        // Thirteen photos into the album: twelve within the hour, one more than an hour after the first.
        repeat(12) { s.b.core.createObject(s.g, album, photo()) }
        world.clock.advance(61 * 60_000L)
        s.b.core.createObject(s.g, album, photo())
        s.appB.refresh()
        s.appA.refresh()

        // The rows are the core's entries, in its order, on both phones.
        val entries = s.a.core.timeline(s.g, emptyList(), 0u, 0u)
        fun shape(app: AppModel) = app.state.value.group!!.timeline.map { row ->
            when (row) {
                is PostRow -> Triple(TimelineKind.POST, 1, listOf(row.id))
                is ActivityRow -> Triple(row.kind, row.count, row.objectIds)
            }
        }
        assertEquals(entries.map { Triple(it.kind, it.count.toInt(), it.objectIds) }, shape(s.appA))
        assertEquals(shape(s.appA), shape(s.appB))
        assertEquals(
            listOf(TimelineKind.PHOTO_ADDED to 1, TimelineKind.PHOTO_ADDED to 12, TimelineKind.POST to 1, TimelineKind.ALBUM_CREATED to 1),
            shape(s.appA).map { it.first to it.second },
        )

        // The folded activity, in words: who, how many, of what.
        val activity = s.groupA().timeline.filterIsInstance<ActivityRow>()
        assertEquals(listOf("Bob added a photo to Summer", "Bob added 12 photos to Summer", "Bob made the album Summer"), activity.map { it.text })
        assertEquals(listOf("You added a photo to Summer", "You added 12 photos to Summer", "You made the album Summer"), s.groupB().timeline.filterIsInstance<ActivityRow>().map { it.text })
        assertEquals(s.b.userId, activity[1].actor)
        assertEquals(album to "Summer", activity[1].subjectId to activity[1].subjectTitle)
        assertEquals(entries[1].objectIds, activity[1].objectIds)

        // The post carries its photo, its comment and its reactions as the core counts them; `mine` only for who reacted.
        val row = s.groupA().posts.single()
        assertEquals(listOf("us"), row.photos.map { it.caption })
        assertEquals(listOf("what a day"), row.comments.map { it.text })
        assertEquals(listOf(ReactionCount("👍", 1u, false)), row.reactions)
        assertEquals(listOf(ReactionCount("👍", 1u, true)), s.groupB().posts.single().reactions)
        assertEquals(entries[2].photoIds to entries[2].commentIds, row.photos.map { it.id } to row.comments.map { it.id })

        // An entry leads to what it is about: the photos added, to their album.
        s.appA.follow(activity[1].lead)
        assertEquals(Section.Photos, s.groupA().section)
        assertEquals(album, s.groupA().openAlbum)
        assertEquals(13, s.groupA().album!!.photos.size)
        s.appA.showSection(Section.Timeline)

        // A post in a subgroup shows in the parent's timeline, with the subgroup's name, on a phone that holds both.
        s.appA.createGroup("Just us", parent = s.g)
        val sub = s.appA.state.value.groups.first { it.view.parentGroupId == s.g }.view.id
        s.a.core.createObject(sub, null, ObjectBody.Post(Post("a secret")))
        s.appA.refresh()
        val secret = s.groupA().posts.first()
        assertEquals(listOf("a secret", sub, "Just us"), listOf(secret.text, secret.groupId, secret.groupName))
        assertNull(s.groupA().posts.last().groupName)
        s.appB.refresh()
        assertEquals(listOf("the trip"), s.groupB().posts.map { it.text })

        // A deleted album leaves no entry.
        s.appB.deleteAlbum(album)
        s.appA.refresh()
        assertTrue(s.groupA().timeline.filterIsInstance<ActivityRow>().isEmpty())
        assertEquals(listOf("a secret", "the trip"), s.groupA().posts.map { it.text })

        // The timeline shows a page of the core's entries, and more when asked.
        assertFalse(s.groupA().timelineHasMore)
        repeat(TIMELINE_PAGE) { s.a.core.createObject(s.g, null, ObjectBody.Post(Post("post $it"))) }
        s.appA.refresh()
        assertEquals(TIMELINE_PAGE, s.groupA().timeline.size)
        assertTrue(s.groupA().timelineHasMore)
        assertEquals("post ${TIMELINE_PAGE - 1}", s.groupA().posts.first().text)
        s.appA.showMoreTimeline()
        assertEquals(TIMELINE_PAGE + 2, s.groupA().timeline.size)
        assertFalse(s.groupA().timelineHasMore)
        assertEquals("the trip", s.groupA().posts.last().text)
    }
}
