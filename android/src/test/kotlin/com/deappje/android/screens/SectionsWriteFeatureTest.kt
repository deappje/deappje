package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.Phone
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.body
import com.deappje.android.model.AppModel
import com.deappje.android.model.Picked
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.addItem
import com.deappje.android.model.addPhotos
import com.deappje.android.model.back
import com.deappje.android.model.captionPhoto
import com.deappje.android.model.closeNote
import com.deappje.android.model.createAlbum
import com.deappje.android.model.createList
import com.deappje.android.model.createNote
import com.deappje.android.model.deleteItem
import com.deappje.android.model.deleteMessage
import com.deappje.android.model.deleteNote
import com.deappje.android.model.draftNote
import com.deappje.android.model.editItem
import com.deappje.android.model.editMessage
import com.deappje.android.model.moveItem
import com.deappje.android.model.noteInEditor
import com.deappje.android.model.noteOffered
import com.deappje.android.model.openAlbum
import com.deappje.android.model.openList
import com.deappje.android.model.openNote
import com.deappje.android.model.openPhoto
import com.deappje.android.model.renameAlbum
import com.deappje.android.model.saveNote
import com.deappje.android.model.sendMessage
import com.deappje.android.model.setRole
import com.deappje.android.model.setCover
import com.deappje.android.model.showSection
import com.deappje.android.model.toggleItem
import com.deappje.android.newGroup
import com.deappje.android.ofType
import java.time.ZoneOffset
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.GroupKind
import uniffi.deappje_core.ObjectBody

/** Feature suite, "Screens": chat, photos with albums, lists and notes. */
class SectionsWriteFeatureTest : HostCoreTest() {
    private val world = World(21)
    private val codec = ImageIoCodec()

    private suspend fun app(phone: Phone): AppModel =
        AppModel(phone.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, images = codec).also { it.start() }

    /** A and B in one group, each with the app open on it. */
    private class Scene(val a: Phone, val b: Phone, val g: String, val appA: AppModel, val appB: AppModel) {
        fun groupA() = appA.state.value.group!!

        fun groupB() = appB.state.value.group!!
    }

    private suspend fun scene(name: String, section: Section): Scene {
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

    @Test
    fun `F67 chat - messages oldest first, a reply shows its parent's excerpt, edit and delete on own messages only`() = runBlocking {
        val s = scene("Chat", Section.Chat)
        s.appA.sendMessage(" hi all ")
        s.appB.sendMessage("hello")
        s.appA.sendMessage("who is in on Friday?")
        s.appA.refresh()
        // Oldest first, on both phones.
        assertEquals(listOf("hi all", "hello", "who is in on Friday?"), s.groupA().chat.map { it.text })
        s.appB.refresh()
        assertEquals(listOf("hi all", "hello", "who is in on Friday?"), s.groupB().chat.map { it.text })
        // Edit and delete are offered on one's own only.
        assertEquals(listOf(true, false, true), s.groupA().chat.map { it.own })
        assertEquals(listOf(false, true, false), s.groupB().chat.map { it.own })

        // A reply shows what it answers: who wrote it and the start of it.
        val question = s.groupB().chat.last()
        s.appB.sendMessage("me", replyTo = question.id)
        val reply = s.groupB().chat.last()
        assertEquals("me", reply.text)
        assertEquals(question.id, reply.replyTo?.id)
        assertEquals("who is in on Friday?", reply.replyTo?.excerpt)
        // It hangs in the thread of what it answers, and a reply to the reply in the same thread.
        assertEquals(question.id, s.b.core.readObject(s.g, reply.id)?.parentId)
        s.appA.refresh()
        s.appA.sendMessage("good", replyTo = reply.id)
        val second = s.groupA().chat.last()
        assertEquals("me", second.replyTo?.excerpt)
        assertEquals(question.id, s.a.core.readObject(s.g, second.id)?.parentId)
        // A long message is quoted by its start.
        val long = "x".repeat(200)
        s.appA.sendMessage(long)
        s.appA.sendMessage("too long", replyTo = s.groupA().chat.last().id)
        assertEquals(80, s.groupA().chat.last().replyTo!!.excerpt.length)
        assertTrue(s.groupA().chat.last().replyTo!!.excerpt.endsWith("…"))

        // Edit one's own: the other phone sees it, still quoting.
        s.appB.refresh()
        s.appB.editMessage(reply.id, "me, and Bob")
        val edited = s.groupB().chat.first { it.id == reply.id }
        assertEquals("me, and Bob", edited.text)
        assertTrue(edited.edited)
        assertEquals(question.id, edited.replyTo?.id)
        // Another member's message is not the reader's to edit: the core says so.
        s.appB.editMessage(question.id, "B's words")
        assertTrue(s.appB.state.value.notice, s.appB.state.value.notice!!.contains("only its author"))
        assertEquals("who is in on Friday?", s.groupB().chat.first { it.id == question.id }.text)

        // Delete one's own. A thread goes with its first message (the core's cascade).
        s.appA.refresh()
        s.appA.deleteMessage(s.groupA().chat.first { it.text == long }.id)
        assertFalse(s.groupA().chat.any { it.text == long || it.text == "too long" })
        // A reply whose quoted message is gone says so.
        s.appB.refresh()
        s.appB.deleteMessage(reply.id)
        s.appA.refresh()
        val orphan = s.groupA().chat.first { it.text == "good" }
        assertEquals(reply.id, orphan.replyTo?.id)
        assertEquals("A message that is gone", orphan.replyTo?.excerpt)
        assertEquals(listOf("hi all", "hello", "who is in on Friday?", "good"), s.groupA().chat.map { it.text })
        assertEquals(s.groupA().chat.map { it.text }, s.groupB().chat.map { it.text })

        // A subgroup that is a side chat is listed in the group's chat, for those who are in it, and is a chat alone.
        s.appA.createGroup("A present for B", parent = s.g, kind = GroupKind.CHAT)
        assertEquals(listOf("A present for B"), s.groupA().sideChats.map { it.name })
        s.appB.refresh()
        assertTrue(s.groupB().sideChats.isEmpty())
        assertEquals(Section.entries, s.groupA().sections)
        s.appA.open(Screen.Group(s.groupA().sideChats.single().id))
        assertEquals("A present for B", s.groupA().name)
        assertEquals(listOf(Section.Chat), s.groupA().sections)
        assertEquals(Section.Chat, s.groupA().section)
        s.appA.showSection(Section.Money)
        assertEquals(Section.Chat, s.groupA().section)
        s.appA.sendMessage("not a word to B")
        assertEquals(listOf("not a word to B"), s.groupA().chat.map { it.text })
        // In the groups list it sits under its parent.
        assertEquals(listOf(0, 1), s.appA.state.value.groups.map { it.depth })
    }

    @Test
    fun `F68 photos - albums with their covers, a photo added to an album shows in it, setting the cover changes the album's tile`() = runBlocking {
        val s = scene("Photos", Section.Photos)
        s.appA.createAlbum(" Summer ")
        s.appA.createAlbum("Autumn")
        // The albums, by title; no cover until one is chosen.
        assertEquals(listOf("Autumn", "Summer"), s.groupA().albums.map { it.title })
        val summer = s.groupA().albums.last().id
        assertNull(s.groupA().albums.last().cover)

        // A photo added to an album shows in it, here and on the other phone.
        s.appA.openAlbum(summer)
        assertEquals("Summer", s.groupA().album?.title)
        s.appA.addPhotos(summer, listOf(Picked(ImageIoCodec.fixedImage(400, 300, seed = 1)), Picked(ImageIoCodec.fixedImage(300, 400, seed = 2))))
        val photos = s.groupA().album!!.photos
        assertEquals(listOf(400 to 300, 300 to 400), photos.map { it.width to it.height })
        assertTrue(photos.all { it.full != null && it.own })
        s.appB.refresh()
        s.appB.openAlbum(summer)
        assertEquals(photos.map { it.id }, s.groupB().album!!.photos.map { it.id })
        assertArrayEquals(photos[0].thumbnail, s.groupB().album!!.photos[0].thumbnail)

        // Setting the cover changes the album's tile; another member may choose another.
        assertNull(s.groupA().album!!.cover)
        s.appA.setCover(summer, photos[1].id)
        assertEquals(photos[1].id, s.groupA().album!!.coverPhotoId)
        assertArrayEquals(photos[1].thumbnail, s.groupA().albums.last().cover)
        s.appB.refresh()
        assertArrayEquals(photos[1].thumbnail, s.groupB().albums.last().cover)
        s.appB.setCover(summer, photos[0].id)
        s.appA.refresh()
        assertArrayEquals(photos[0].thumbnail, s.groupA().albums.last().cover)

        // A photo full size: the thumbnail at once, then the file the core downloads and decrypts; its caption is editable.
        s.appB.openPhoto(photos[0].id)
        assertEquals(photos[0].id, s.groupB().photo?.id)
        val full = ImageIoCodec.decode(s.groupB().photoFull!!)!!
        assertEquals(400 to 300, full.width to full.height)
        s.appB.captionPhoto(photos[0].id, "the beach")
        assertEquals("the beach", s.groupB().photo?.caption)
        s.appA.refresh()
        assertEquals("the beach", s.groupA().album!!.photos[0].caption)

        // Back closes what is open, one step at a time: the photo, the album, then the group.
        s.appB.back()
        assertNull(s.groupB().openPhoto)
        assertNull(s.groupB().photoFull)
        assertEquals(summer, s.groupB().openAlbum)
        s.appB.back()
        assertNull(s.groupB().openAlbum)
        assertEquals(Section.Photos, s.groupB().section)

        // Renaming keeps the cover; a deleted photo leaves the album.
        s.appA.renameAlbum(summer, "Summer 2026")
        assertEquals(listOf("Autumn", "Summer 2026"), s.groupA().albums.map { it.title })
        assertEquals(photos[0].id, s.groupA().album!!.coverPhotoId)
        s.a.core.deleteObject(s.g, photos[1].id)
        s.appA.refresh()
        assertEquals(listOf(photos[0].id), s.groupA().album!!.photos.map { it.id })
        assertEquals(1, ofType<ObjectBody.Photo>(s.a, s.g).size)
    }

    @Test
    fun `F69 lists - a todo list's items in pos order, a tick toggles, a reorder holds after a sync`() = runBlocking {
        val s = scene("Lists", Section.Lists)
        s.appA.createList("Shopping")
        val list = s.groupA().lists.single().id
        s.appA.openList(list)
        for (text in listOf("milk", "eggs", "bread")) s.appA.addItem(list, text)
        fun items(app: AppModel) = app.state.value.group!!.list!!.items
        // In the order they were added, each after the last.
        assertEquals(listOf("milk", "eggs", "bread"), items(s.appA).map { it.text })
        assertEquals(listOf(1.0, 2.0, 3.0), items(s.appA).map { it.pos })
        s.appB.refresh()
        s.appB.openList(list)
        assertEquals(listOf("milk", "eggs", "bread"), items(s.appB).map { it.text })

        // A tick toggles, and the other phone sees it; an untick too.
        val eggs = items(s.appA)[1].id
        s.appA.toggleItem(eggs)
        assertEquals(listOf(false, true, false), items(s.appA).map { it.done })
        s.appB.refresh()
        assertEquals(listOf(false, true, false), items(s.appB).map { it.done })
        s.appB.toggleItem(eggs)
        s.appA.refresh()
        assertEquals(listOf(false, false, false), items(s.appA).map { it.done })

        // A reorder: bread to the top. It holds after a sync, on both phones, and nothing is duplicated.
        val bread = items(s.appA)[2].id
        s.appA.moveItem(bread, 0)
        assertEquals(listOf("bread", "milk", "eggs"), items(s.appA).map { it.text })
        s.appA.refresh()
        s.appB.refresh()
        assertEquals(listOf("bread", "milk", "eggs"), items(s.appA).map { it.text })
        assertEquals(listOf("bread", "milk", "eggs"), items(s.appB).map { it.text })
        // Between two others, and to the end.
        s.appB.moveItem(bread, 1)
        assertEquals(listOf("milk", "bread", "eggs"), items(s.appB).map { it.text })
        s.appB.moveItem(items(s.appB)[0].id, 2)
        assertEquals(listOf("bread", "eggs", "milk"), items(s.appB).map { it.text })
        s.appA.refresh()
        assertEquals(listOf("bread", "eggs", "milk"), items(s.appA).map { it.text })
        assertEquals(3, ofType<ObjectBody.TodoItem>(s.a, s.g).size)

        // An assignee and a due date; a tick made meanwhile on the other phone is kept beside them.
        s.appA.toggleItem(bread)
        s.appB.editItem(bread, "brown bread", s.b.userId, 1_800_000_000_000)
        s.appA.refresh()
        val edited = items(s.appA).first { it.id == bread }
        assertEquals("brown bread", edited.text)
        assertEquals(s.b.userId, edited.assignee)
        assertEquals(1_800_000_000_000, edited.dueMs)
        assertTrue(edited.done)

        // A new item goes to the end; a deleted one is gone.
        s.appA.addItem(list, "butter")
        assertEquals(listOf("brown bread", "eggs", "milk", "butter"), items(s.appA).map { it.text })
        s.appA.deleteItem(eggs)
        s.appB.refresh()
        assertEquals(listOf("brown bread", "milk", "butter"), items(s.appB).map { it.text })
    }

    @Test
    fun `F80 notes - the notes by title, an edit saved on one device and another on a second merge after both sync`() = runBlocking {
        val s = scene("Notes", Section.Notes)
        s.appA.createNote("Plan")
        s.appA.draftNote("milk\n")
        s.appA.closeNote()
        s.appA.createNote("Agenda")
        s.appA.closeNote()
        // The notes by title.
        assertEquals(listOf("Agenda", "Plan"), s.groupA().notes.map { it.title })
        val plan = s.groupA().notes.last().id
        s.appB.refresh()
        assertEquals(listOf("Agenda", "Plan"), s.groupB().notes.map { it.title })

        // Both open the note and write, neither having seen the other's writing.
        s.appA.openNote(plan)
        s.appB.openNote(plan)
        val editorA = Editor(s.appA)
        val editorB = Editor(s.appB)
        assertEquals("milk\n", editorA.text)
        assertEquals("milk\n", editorB.text)
        editorA.type("milk\neggs\n")
        editorB.type("bread\nmilk\n")
        // Each saves; after both sync the two edits are one text on both phones.
        s.appA.saveNote()
        s.appB.saveNote()
        s.appA.refresh()
        assertEquals("bread\nmilk\neggs\n", editorA.drawn().text)
        assertEquals("bread\nmilk\neggs\n", editorB.drawn().text)
        assertEquals("bread\nmilk\neggs\n", s.a.core.readNote(s.g, plan))
        // The editor is told when another device's writing arrived, and only then.
        assertEquals(1, s.groupA().note?.revision)
        assertEquals(1, s.groupB().note?.revision)

        // What is in the editor when a sync comes is saved around it, so nothing another device wrote is overwritten.
        editorA.type("bread\nmilk\neggs\nbutter\n")
        editorB.type("bread\nmilk\neggs\n\ncheese\n")
        s.appA.refresh()
        s.appB.refresh()
        s.appA.refresh()
        val merged = s.a.core.readNote(s.g, plan)
        assertEquals(merged, s.b.core.readNote(s.g, plan))
        assertTrue(merged, merged.contains("butter") && merged.contains("cheese"))
        assertEquals(merged, editorA.drawn().text)
        assertEquals(merged, editorB.drawn().text)
        // A sync that brings nothing leaves the editor alone.
        val revision = s.groupA().note!!.revision
        editorA.type(merged + "more")
        s.appA.refresh()
        assertEquals(revision, s.groupA().note!!.revision)
        assertEquals(merged + "more", s.groupA().note!!.text)
        // An editor drawn again (another section and back) starts from what was typed, saved or not.
        editorA.type(merged + "more and more")
        assertEquals(merged + "more and more", s.appA.noteInEditor())
        s.appA.saveNote()
        assertEquals(merged + "more and more", s.groupA().note!!.text)
        assertEquals(merged + "more and more", editorA.drawn().text)

        // The title is the note's own field; the list follows it.
        s.appA.saveNote("Plan B")
        assertEquals("Plan B", s.groupA().note?.title)
        s.appB.refresh()
        assertEquals("Plan B", s.groupB().note?.title)
        assertEquals(listOf("Agenda", "Plan B"), s.groupB().notes.map { it.title })

        // Back leaves the editor; a note deleted elsewhere closes it.
        s.appA.back()
        assertNull(s.groupA().note)
        assertNotNull(s.groupB().note)
        s.appA.deleteNote(plan)
        s.appB.refresh()
        assertNull(s.groupB().note)
        assertEquals(listOf("Agenda"), s.groupB().notes.map { it.title })
        assertFalse(ofType<ObjectBody.NoteUpdate>(s.b, s.g).any { it.parentId == plan })
        assertEquals("Agenda", body<ObjectBody.Note>(s.b.core.readObject(s.g, s.groupB().notes.single().id)).v1.title)
    }

    @Test
    fun `F38 note sessions - what is typed while a sync brings another's writing is merged with it, never replaced`() = runBlocking {
        val s = scene("Notes", Section.Notes)
        s.appA.createNote("Plan")
        Editor(s.appA).type("one\n")
        s.appA.saveNote()
        val plan = s.groupA().note!!.id
        s.appB.refresh()
        s.appB.openNote(plan)
        val editorA = Editor(s.appA)
        val editorB = Editor(s.appB)
        assertEquals("one\n", editorB.text)

        // A saves another line. B is typing; B's sync brings A's line under B's open editor.
        editorA.type("one\ntwo\n")
        s.appA.saveNote()
        editorB.type("zero\none\n")
        s.appB.refresh()
        // The save came back merged, and before the screen caught up B typed on: B's text stays as B typed it.
        editorB.type("zero\none\nand a half\n")
        assertEquals("zero\none\nand a half\n", editorB.drawn().text)
        // The next save sends only what was typed since, and both changes are in the note.
        s.appB.refresh()
        val merged = s.b.core.readNote(s.g, plan)
        assertTrue(merged, listOf("zero", "one", "two", "and a half").all { merged.contains(it) })
        assertEquals(merged, editorB.drawn().text)
        // Nothing was written twice, and A reads the same.
        s.appA.refresh()
        assertEquals(merged, editorA.drawn().text)
        assertEquals(merged, s.a.core.readNote(s.g, plan))
        assertEquals(1, Regex("zero").findAll(merged).count())
        assertEquals(1, Regex("and a half").findAll(merged).count())
        assertEquals(1, Regex("two").findAll(merged).count())

        // A merged text nobody answered for is not saved over: with the screen not drawn, a second sync writes nothing wrong.
        editorA.type(merged + "three\n")
        s.appA.saveNote()
        s.appB.refresh()
        s.appB.refresh()
        assertEquals(merged + "three\n", editorB.drawn().text)
        assertEquals(merged + "three\n", s.b.core.readNote(s.g, plan))

        // A viewer's editor saves nothing and still follows what others write.
        s.appA.setRole(s.b.core.userId()!!, "viewer")
        s.appB.refresh()
        assertFalse(s.groupB().canWrite)
        editorA.type(merged + "three\nfour\n")
        s.appA.saveNote()
        s.appB.refresh()
        assertEquals(merged + "three\nfour\n", editorB.drawn().text)
        assertNull(s.appB.state.value.notice)

        // Leaving the editor closes its sessions: the core holds none of them afterwards.
        s.appB.back()
        assertNull(s.groupB().note)
        assertNull(s.appB.noteInEditor())
    }

    /**
     * What the note editor's composable does, without Compose: it holds
     * the text on the screen, tells the model what is typed, and when the
     * note's revision moved asks the model whether the merged text is its
     * to take.
     */
    private class Editor(private val app: AppModel) {
        var text: String = app.noteInEditor()!!
            private set
        private var seen = app.state.value.group!!.note!!.revision

        fun type(text: String) {
            this.text = text
            app.draftNote(text)
        }

        /** The screen catches up with the state. */
        fun drawn(): Editor {
            val note = app.state.value.group!!.note!!
            if (note.revision != seen) {
                seen = note.revision
                app.noteOffered(note.id, note.revision, text)?.let { text = it }
            }
            return this
        }
    }
}
