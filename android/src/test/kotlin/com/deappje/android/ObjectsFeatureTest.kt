package com.deappje.android

import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Ignore
import org.junit.Test
import uniffi.deappje_core.Album
import uniffi.deappje_core.Answer
import uniffi.deappje_core.AnswerKind
import uniffi.deappje_core.Birthday
import uniffi.deappje_core.Comment
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.Event
import uniffi.deappje_core.Expense
import uniffi.deappje_core.ExpenseKind
import uniffi.deappje_core.ExpensePool
import uniffi.deappje_core.Geo
import uniffi.deappje_core.MemberProfile
import uniffi.deappje_core.Message
import uniffi.deappje_core.Note
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Participant
import uniffi.deappje_core.Photo
import uniffi.deappje_core.Poll
import uniffi.deappje_core.PollKind
import uniffi.deappje_core.PollOption
import uniffi.deappje_core.Post
import uniffi.deappje_core.Reaction
import uniffi.deappje_core.Settlement
import uniffi.deappje_core.ShareStatus
import uniffi.deappje_core.Split
import uniffi.deappje_core.TicketShare
import uniffi.deappje_core.TodoItem
import uniffi.deappje_core.TodoList
import uniffi.deappje_core.Venue
import uniffi.deappje_core.VenueCategory
import uniffi.deappje_core.Vote

/**
 * Feature suite, "Object types" (docs/01-deappje/03-testing.md): one
 * scenario per type, each create, readObject, listObjects by type, edit
 * where the strategy allows, delete, and the other device seeing each step.
 * The fields are the core's (docs/01-deappje/06-object-types.md,
 * core/src/types.rs) as the bindings name them.
 */
class ObjectsFeatureTest : HostCoreTest() {
    private val world = World(14)
    private val day = 24L * 60 * 60 * 1000

    /** A and B in a group B joined; every step below is seen from the other device after a sync. */
    private class Scene(val a: Phone, val b: Phone, val g: String, val userA: String, val userB: String, val userC: String)

    private suspend fun scene(name: String): Scene {
        val (userA, userB, userC) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, name)
        addMember(a, b, g)
        return Scene(a, b, g, userA, userB, userC)
    }

    private fun post(text: String): ObjectBody = ObjectBody.Post(Post(text))

    private fun comment(text: String): ObjectBody = ObjectBody.Comment(Comment(text))

    private fun reaction(emoji: String): ObjectBody = ObjectBody.Reaction(Reaction(emoji))

    private suspend fun photo(by: Phone, g: String, parent: String, caption: String = ""): String =
        by.core.createObject(g, parent, ObjectBody.Photo(Photo(640u, 480u, null, caption, byteArrayOf(1, 2, 3), null)))

    private suspend fun invalid(call: suspend () -> Unit) = assertTrue(failure(call) is CoreException.Invalid)

    private suspend fun forbidden(call: suspend () -> Unit) = assertTrue(failure(call) is CoreException.Forbidden)

    @Test
    fun `F20 post`() = runBlocking {
        val s = scene("Posts")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val p = post(a, g, "hello")
        val mine = a.core.readObject(g, p)!!
        assertEquals(s.userA, mine.author)
        assertTrue(mine.pending)
        assertEquals(0L, mine.seq)
        assertEquals("hello", body<ObjectBody.Post>(mine).v1.text)
        assertNull(mine.parentId)
        assertEquals(mine.authoredAtMs, mine.editedAtMs)
        syncAll(a, b)
        val seen = b.core.readObject(g, p)!!
        assertEquals(s.userA, seen.author)
        assertFalse(seen.pending)
        assertEquals("hello", body<ObjectBody.Post>(seen).v1.text)
        assertEquals(listOf(p), ofType<ObjectBody.Post>(b, g).map { it.id })

        // The author's device edits; the other sees the edit and its time.
        a.core.editObject(g, p, post("hello, edited"))
        syncAll(a, b)
        val edited = b.core.readObject(g, p)!!
        assertEquals(post("hello, edited"), edited.body)
        assertTrue(edited.editedAtMs > edited.authoredAtMs)
        assertEquals(mine.authoredAtMs, edited.authoredAtMs)
        // Another member's edit is refused: only the author's devices edit a
        // post; others add children.
        forbidden { b.core.editObject(g, p, post("B's words")) }
        assertFalse(b.core.readObject(g, p)!!.pending)
        assertEquals(post("hello, edited"), b.core.readObject(g, p)?.body)

        // A comment and a photo under it, from B; A's delete takes them along.
        val c = b.core.createObject(g, p, comment("nice"))
        val ph = photo(b, g, p)
        syncAll(b, a)
        assertEquals(p, a.core.readObject(g, c)?.parentId)
        assertEquals(p, a.core.readObject(g, ph)?.parentId)
        a.core.deleteObject(g, p)
        for (id in listOf(p, c, ph)) assertNull(a.core.readObject(g, id))
        syncAll(a, b)
        for (id in listOf(p, c, ph)) assertNull(b.core.readObject(g, id))
        assertTrue(ofType<ObjectBody.Post>(b, g).isEmpty())
        assertTrue(ofType<ObjectBody.Comment>(b, g).isEmpty())
    }

    @Test
    fun `F21 comment`() = runBlocking {
        val s = scene("Comments")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val p = post(a, g, "a post")
        val ph = photo(a, g, p)
        val v = a.core.createObject(g, null, ObjectBody.Venue(Venue("The Pub", VenueCategory.PUB, "", null, "", "")))
        syncAll(a, b)
        val c1 = b.core.createObject(g, p, comment("on the post"))
        val c2 = b.core.createObject(g, ph, comment("on the photo"))
        val c3 = b.core.createObject(g, v, comment("on the venue"))
        invalid { b.core.createObject(g, null, comment("orphan")) }
        invalid { b.core.createObject(g, p, comment("  ")) }
        syncAll(b, a)
        val seen = ofType<ObjectBody.Comment>(a, g)
        assertEquals(mapOf(c1 to p, c2 to ph, c3 to v), seen.associate { it.id to it.parentId })
        assertTrue(seen.all { it.author == s.userB })

        b.core.editObject(g, c1, comment("on the post, edited"))
        syncAll(b, a)
        assertEquals(comment("on the post, edited"), a.core.readObject(g, c1)?.body)

        // Each goes with its parent.
        a.core.deleteObject(g, v)
        a.core.deleteObject(g, ph)
        syncAll(a, b)
        assertNull(b.core.readObject(g, c3))
        assertNull(b.core.readObject(g, c2))
        assertEquals(p, b.core.readObject(g, c1)?.parentId)
        b.core.deleteObject(g, c1)
        syncAll(b, a)
        assertTrue(ofType<ObjectBody.Comment>(a, g).isEmpty())
        assertNotNull(a.core.readObject(g, p))
    }

    @Test
    fun `F22 reaction`() = runBlocking {
        val s = scene("Reactions")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val p = post(a, g, "react to this")
        syncAll(a, b)
        // The core derives the per-user singleton id: UUIDv5(parent, user).
        val r1 = a.core.createObject(g, p, reaction("👍"))
        assertEquals(uuidV5(p, uuidBytes(s.userA)), r1)
        syncAll(a, b)
        val seen = b.core.readObject(g, r1)!!
        assertEquals(p, seen.parentId)
        assertEquals(s.userA, seen.author)
        assertEquals(reaction("👍"), seen.body)

        // A second createObject by the same user edits the same object: one
        // reaction per user per target; nobody else edits it.
        assertEquals(r1, a.core.createObject(g, p, reaction("❤️")))
        assertEquals(1, ofType<ObjectBody.Reaction>(a, g).count { it.parentId == p && it.author == s.userA })
        assertEquals(reaction("❤️"), a.core.readObject(g, r1)?.body)
        forbidden { b.core.editObject(g, r1, reaction("x")) }
        syncAll(a, b)
        assertEquals(1, ofType<ObjectBody.Reaction>(b, g).count { it.parentId == p && it.author == s.userA })
        assertEquals(reaction("❤️"), b.core.readObject(g, r1)?.body)

        // Two users' reactions are two objects; A's other device reads both.
        val r2 = b.core.createObject(g, p, reaction("😂"))
        assertEquals(uuidV5(p, uuidBytes(s.userB)), r2)
        assertNotEquals(r1, r2)
        syncAll(b, a)
        assertEquals(listOf(r1, r2).sorted(), ofType<ObjectBody.Reaction>(a, g).map { it.id }.sorted())
        val a2 = world.phone(s.userA)
        addOwnDevice(a, a2, g)
        assertEquals(setOf(r1 to s.userA, r2 to s.userB), ofType<ObjectBody.Reaction>(a2, g).map { it.id to it.author }.toSet())
        invalid { a.core.createObject(g, p, reaction("")) }

        b.core.deleteObject(g, r2)
        syncAll(b, a)
        assertNull(a.core.readObject(g, r2))
        assertNotNull(a.core.readObject(g, r1))
    }

    @Test
    fun `F23 photo`() = runBlocking {
        val s = scene("Photos")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val p = post(a, g, "with a photo")
        syncAll(a, b)
        val thumbnail = ByteArray(64) { ((it * 7) % 256).toByte() }
        val ph = b.core.createObject(g, p, ObjectBody.Photo(Photo(640u, 480u, null, "us", thumbnail, null)))
        invalid { b.core.createObject(g, p, ObjectBody.Photo(Photo(0u, 480u, null, "", ByteArray(0), null))) }
        val bytes = ByteArray(1000) { (it % 251).toByte() }
        val file = b.core.uploadFile(g, ph, "full", bytes)
        assertEquals("full", file.slot)
        assertEquals(1000L + 24 + 16, file.size)
        assertEquals(32, file.sha256.size)
        assertEquals(32, file.contentKey.size)
        assertTrue(world.server.hasBlob("g/$g/o/$ph/full"))
        b.core.editObject(g, ph, ObjectBody.Photo(Photo(640u, 480u, null, "us", thumbnail, file)))
        syncAll(b, a)

        val seen = a.core.readObject(g, ph)!!
        assertEquals(p, seen.parentId)
        assertEquals(s.userB, seen.author)
        assertFalse(seen.pending)
        val f = body<ObjectBody.Photo>(seen).v1
        assertArrayEquals(thumbnail, f.thumbnail)
        assertSame(file, f.full)
        assertEquals(Triple(640u, 480u, "us"), Triple(f.width, f.height, f.caption))
        assertArrayEquals(bytes, a.core.downloadFile(g, ph, f.full!!))
        assertEquals(listOf(ph), ofType<ObjectBody.Photo>(a, g).map { it.id })
        // The caption is the photo's editable part.
        a.core.editObject(g, ph, ObjectBody.Photo(f.copy(caption = "all of us")))
        syncAll(a, b)
        val captioned = body<ObjectBody.Photo>(b.core.readObject(g, ph)).v1
        assertEquals("all of us", captioned.caption)
        assertSame(file, captioned.full)

        // The file goes from the bucket once the tombstone is pushed.
        b.core.deleteObject(g, ph)
        assertTrue(world.server.hasBlob("g/$g/o/$ph/full"))
        syncAll(b, a)
        assertFalse(world.server.hasBlob("g/$g/o/$ph/full"))
        assertNull(a.core.readObject(g, ph))
        assertTrue(ofType<ObjectBody.Photo>(a, g).isEmpty())
    }

    @Test
    fun `F24 album`() = runBlocking {
        val s = scene("Albums")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val al = a.core.createObject(g, null, ObjectBody.Album(Album("Summer", null)))
        invalid { a.core.createObject(g, null, ObjectBody.Album(Album(" ", null))) }
        val ph1 = photo(a, g, al, "beach")
        val ph2 = photo(a, g, al, "hills")
        syncAll(a, b)
        assertEquals(Album("Summer", null), body<ObjectBody.Album>(b.core.readObject(g, al)).v1)
        assertEquals(listOf(al, al), ofType<ObjectBody.Photo>(b, g).map { it.parentId })
        assertEquals(listOf(al), ofType<ObjectBody.Album>(b, g).map { it.id })

        // Offline: A renames, B picks a cover; the rebase keeps both.
        a.core.editObject(g, al, ObjectBody.Album(Album("Summer 2026", null)))
        b.core.editObject(g, al, ObjectBody.Album(Album("Summer", ph1)))
        a.core.sync()
        val rebased = b.core.sync()
        assertTrue(rebased.invalid.isEmpty())
        a.core.sync()
        assertEquals(Album("Summer 2026", ph1), body<ObjectBody.Album>(a.core.readObject(g, al)).v1)
        assertEquals(Album("Summer 2026", ph1), body<ObjectBody.Album>(b.core.readObject(g, al)).v1)

        a.core.deleteObject(g, al)
        syncAll(a, b)
        for (id in listOf(al, ph1, ph2)) assertNull(b.core.readObject(g, id))
    }

    @Test
    fun `F25 todo list and items`() = runBlocking {
        val s = scene("Todos")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val list = a.core.createObject(g, null, ObjectBody.TodoList(TodoList("Shopping")))
        suspend fun item(text: String, pos: Double) = a.core.createObject(g, list, ObjectBody.TodoItem(TodoItem(text, false, null, null, pos)))
        val i1 = item("milk", 1.0)
        val i2 = item("eggs", 2.0)
        val i3 = item("bread", 3.0)
        invalid { a.core.createObject(g, null, ObjectBody.TodoItem(TodoItem("orphan", false, null, null, 1.0))) }
        syncAll(a, b)
        suspend fun ordered(by: Phone) = ofType<ObjectBody.TodoItem>(by, g)
            .filter { it.parentId == list }
            .map { (it.body as ObjectBody.TodoItem).v1 }
            .sortedBy { it.pos }
            .map { it.text }
        assertEquals(listOf("milk", "eggs", "bread"), ordered(b))

        // Tick and untick the same item offline. A boolean changes from one
        // base in one direction only, so the ticks agree; the later push
        // settles the field, and B's assignee is kept beside A's tick.
        suspend fun current(by: Phone, id: String) = body<ObjectBody.TodoItem>(by.core.readObject(g, id)).v1
        a.core.editObject(g, i1, ObjectBody.TodoItem(current(a, i1).copy(done = true)))
        b.core.editObject(g, i1, ObjectBody.TodoItem(current(b, i1).copy(done = true, assignee = s.userB)))
        a.core.sync()
        assertTrue(b.core.sync().invalid.isEmpty())
        a.core.sync()
        assertEquals(true to s.userB, current(a, i1).let { it.done to it.assignee })
        assertEquals(true to s.userB, current(b, i1).let { it.done to it.assignee })
        // The untick, from the ticked base, lands on the other device.
        b.core.editObject(g, i1, ObjectBody.TodoItem(current(b, i1).copy(done = false)))
        syncAll(b, a)
        assertFalse(current(a, i1).done)

        // A move is a `pos` edit: both devices move "bread" offline, the
        // later push wins, and the list has three items either way.
        a.core.editObject(g, i3, ObjectBody.TodoItem(current(a, i3).copy(pos = 0.5)))
        b.core.editObject(g, i3, ObjectBody.TodoItem(current(b, i3).copy(pos = 1.5)))
        a.core.sync()
        b.core.sync()
        a.core.sync()
        assertEquals(listOf("milk", "bread", "eggs"), ordered(a))
        assertEquals(listOf("milk", "bread", "eggs"), ordered(b))
        assertEquals(1.5, current(a, i3).pos, 0.0)
        assertEquals(3, ofType<ObjectBody.TodoItem>(a, g).size)

        a.core.deleteObject(g, i2)
        syncAll(a, b)
        assertEquals(listOf("milk", "bread"), ordered(b))
        b.core.deleteObject(g, list)
        syncAll(b, a)
        assertTrue(ofType<ObjectBody.TodoItem>(a, g).isEmpty())
        assertNull(a.core.readObject(g, list))
    }

    @Test
    fun `F26 note`() = runBlocking {
        val s = scene("Notes")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val n = a.core.createObject(g, null, ObjectBody.Note(Note("Plan")))
        assertTrue(a.core.saveNote(g, n, "milk\n"))
        assertFalse(a.core.saveNote(g, n, "milk\n"))
        syncAll(a, b)
        assertEquals("milk\n", b.core.readNote(g, n))
        assertEquals(listOf(n), ofType<ObjectBody.NoteUpdate>(b, g).map { it.parentId })

        // Offline, different insertions on each device: one text afterwards.
        assertTrue(a.core.saveNote(g, n, "milk\neggs\n"))
        assertTrue(b.core.saveNote(g, n, "bread\nmilk\n"))
        syncAll(a, b)
        syncAll(a, b)
        val text = a.core.readNote(g, n)
        assertEquals("bread\nmilk\neggs\n", text)
        assertEquals(text, b.core.readNote(g, n))
        assertEquals(3, ofType<ObjectBody.NoteUpdate>(a, g).size)

        // A title edit is a rebase beside B's update.
        a.core.editObject(g, n, ObjectBody.Note(Note("Plan B")))
        b.core.saveNote(g, n, "bread\nmilk\neggs\nbutter\n")
        syncAll(a, b)
        syncAll(a, b)
        assertEquals(ObjectBody.Note(Note("Plan B")), b.core.readObject(g, n)?.body)
        assertEquals("bread\nmilk\neggs\nbutter\n", a.core.readNote(g, n))

        // The note's delete cascades to its updates.
        a.core.deleteObject(g, n)
        syncAll(a, b)
        assertNull(b.core.readObject(g, n))
        assertTrue(ofType<ObjectBody.NoteUpdate>(b, g).isEmpty())
        assertTrue(ofType<ObjectBody.NoteUpdate>(a, g).isEmpty())
    }

    @Test
    fun `F27 expense pool, expense, settlement`() = runBlocking {
        val s = scene("Expenses")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val (userA, userB, userC) = Triple(s.userA, s.userB, s.userC)
        fun pool(title: String): ObjectBody = ObjectBody.ExpensePool(ExpensePool(title, false))
        fun expense(e: Expense): ObjectBody = ObjectBody.Expense(e)
        val poolId = a.core.generalPoolId(g)
        assertEquals(poolId, b.core.generalPoolId(g))
        assertEquals(uuidV5(g, "pool".toByteArray()), poolId)
        a.core.createObjectWithId(g, poolId, null, pool("General"))
        assertEquals(pool("General"), a.core.readObject(g, poolId)?.body)
        syncAll(a, b)
        // Created again, the singleton is edited, not replaced.
        b.core.createObjectWithId(g, poolId, null, pool("Shared"))
        val again = b.core.readObject(g, poolId)!!
        assertEquals(userA, again.author)
        assertTrue(again.pending)
        assertEquals(pool("Shared"), again.body)
        syncAll(b, a)
        assertEquals(listOf(poolId to pool("Shared")), ofType<ObjectBody.ExpensePool>(a, g).map { it.id to it.body })

        val date = 1_800_000L * 1000
        val two = listOf(Participant(userA, 0), Participant(userB, 0))
        val dinner = Expense(3000, "EUR", userA, two, Split.EQUAL, ExpenseKind.EXPENSE, "dinner", date)
        val e1 = a.core.createObject(g, poolId, expense(dinner))
        val e2 = a.core.createObject(g, poolId, expense(dinner.copy(description = "taxi", split = Split.WEIGHTS, participants = listOf(Participant(userA, 1), Participant(userB, 2)))))
        val e3 = a.core.createObject(g, poolId, expense(dinner.copy(description = "tickets", split = Split.EXACT, participants = listOf(Participant(userA, 1000), Participant(userB, 2000)))))
        invalid { a.core.createObject(g, poolId, expense(dinner.copy(split = Split.EXACT, participants = listOf(Participant(userA, 1000), Participant(userB, 1000))))) }
        invalid { a.core.createObject(g, poolId, expense(dinner.copy(currency = "eur"))) }
        invalid { a.core.createObject(g, null, expense(dinner)) }
        syncAll(a, b)
        assertEquals(listOf(poolId, poolId, poolId), ofType<ObjectBody.Expense>(b, g).map { it.parentId })
        assertEquals(dinner, body<ObjectBody.Expense>(b.core.readObject(g, e1)).v1)
        assertEquals(Split.WEIGHTS, body<ObjectBody.Expense>(b.core.readObject(g, e2)).v1.split)
        assertEquals(listOf(Participant(userA, 1000), Participant(userB, 2000)), body<ObjectBody.Expense>(b.core.readObject(g, e3)).v1.participants)

        // Offline, A changes the amount and B adds a participant; both kept.
        a.core.editObject(g, e1, expense(dinner.copy(amount = 3600)))
        b.core.editObject(g, e1, expense(dinner.copy(participants = two + Participant(userC, 0))))
        a.core.sync()
        assertTrue(b.core.sync().invalid.isEmpty())
        a.core.sync()
        val merged = dinner.copy(amount = 3600, participants = two + Participant(userC, 0))
        assertEquals(merged, body<ObjectBody.Expense>(a.core.readObject(g, e1)).v1)
        assertEquals(merged, body<ObjectBody.Expense>(b.core.readObject(g, e1)).v1)

        // A settlement is append-only: an edit is refused, by its author too;
        // a delete is allowed.
        val paid = Settlement(userB, userA, 1500, "EUR", date)
        val st = b.core.createObject(g, poolId, ObjectBody.Settlement(paid))
        invalid { b.core.createObject(g, poolId, ObjectBody.Settlement(paid.copy(to = userB))) }
        syncAll(b, a)
        val seen = a.core.readObject(g, st)!!
        assertEquals(poolId, seen.parentId)
        assertEquals(userB, seen.author)
        assertEquals(ObjectBody.Settlement(paid), seen.body)
        forbidden { b.core.editObject(g, st, ObjectBody.Settlement(paid.copy(amount = 1600))) }
        forbidden { a.core.editObject(g, st, ObjectBody.Settlement(paid.copy(amount = 1600))) }
        assertEquals(paid, body<ObjectBody.Settlement>(b.core.readObject(g, st)).v1)
        a.core.deleteObject(g, st)
        syncAll(a, b)
        assertNull(b.core.readObject(g, st))

        // A ticket kind expense splits equally, or is refused.
        val tickets = a.core.createObject(g, poolId, expense(dinner.copy(description = "concert", kind = ExpenseKind.TICKET)))
        invalid { a.core.createObject(g, poolId, expense(dinner.copy(kind = ExpenseKind.TICKET, split = Split.WEIGHTS, participants = listOf(Participant(userA, 1), Participant(userB, 2))))) }
        syncAll(a, b)
        assertEquals(ExpenseKind.TICKET, body<ObjectBody.Expense>(b.core.readObject(g, tickets)).v1.kind)
        a.core.deleteObject(g, e2)
        syncAll(a, b)
        assertEquals(listOf(e1, e3, tickets).sorted(), ofType<ObjectBody.Expense>(b, g).map { it.id }.sorted())
    }

    @Test
    fun `F28 ticket share`() = runBlocking {
        val s = scene("Tickets")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val (userA, userB) = s.userA to s.userB
        val poolId = a.core.generalPoolId(g)
        a.core.createObjectWithId(g, poolId, null, ObjectBody.ExpensePool(ExpensePool("General", false)))
        val two = listOf(Participant(userA, 0), Participant(userB, 0))
        val concert = a.core.createObject(g, poolId, ObjectBody.Expense(Expense(9000, "EUR", userA, two, Split.EQUAL, ExpenseKind.TICKET, "concert", 0)))
        val share = a.core.createObject(g, concert, ObjectBody.TicketShare(TicketShare(userA, "", ShareStatus.HELD, null)))
        invalid { a.core.createObject(g, concert, ObjectBody.TicketShare(TicketShare(null, "", ShareStatus.HELD, null))) }
        val pdf = ByteArray(300) { ((it * 13) % 256).toByte() }
        val file = a.core.uploadFile(g, share, "file", pdf)
        assertTrue(world.server.hasBlob("g/$g/o/$share/file"))
        a.core.editObject(g, share, ObjectBody.TicketShare(TicketShare(userA, "", ShareStatus.HELD, file)))
        syncAll(a, b)
        val seen = body<ObjectBody.TicketShare>(b.core.readObject(g, share)).v1
        assertEquals(userA to ShareStatus.HELD, seen.holderUserId to seen.status)
        assertSame(file, seen.file)
        assertArrayEquals(pdf, b.core.downloadFile(g, share, seen.file!!))
        assertEquals(listOf(concert), ofType<ObjectBody.TicketShare>(b, g).map { it.parentId })

        // A transfer edits the holder; the new holder marks it used.
        a.core.editObject(g, share, ObjectBody.TicketShare(seen.copy(holderUserId = userB, status = ShareStatus.OFFERED)))
        syncAll(a, b)
        val offered = body<ObjectBody.TicketShare>(b.core.readObject(g, share)).v1
        assertEquals(userB to ShareStatus.OFFERED, offered.holderUserId to offered.status)
        assertSame(file, offered.file)
        b.core.editObject(g, share, ObjectBody.TicketShare(seen.copy(holderUserId = userB, status = ShareStatus.USED)))
        syncAll(b, a)
        assertEquals(ShareStatus.USED, body<ObjectBody.TicketShare>(a.core.readObject(g, share)).v1.status)
        // A plus-one holds by name.
        val cousin = a.core.createObject(g, concert, ObjectBody.TicketShare(TicketShare(null, "Bob's cousin", ShareStatus.HELD, null)))
        syncAll(a, b)
        assertEquals("Bob's cousin", body<ObjectBody.TicketShare>(b.core.readObject(g, cousin)).v1.holderName)

        a.core.deleteObject(g, concert)
        syncAll(a, b)
        assertTrue(ofType<ObjectBody.TicketShare>(b, g).isEmpty())
    }

    @Test
    fun `F29 event`() = runBlocking {
        val s = scene("Calendar")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        fun event(e: Event): ObjectBody = ObjectBody.Event(e)
        val dinner = Event("Dinner", 10 * day, 10 * day + 2 * 3600 * 1000, false, "The Pub", null, false)
        val ev = a.core.createObject(g, null, event(dinner))
        val early = failure { a.core.createObject(g, null, event(dinner.copy(ends = dinner.starts - 1))) }
        assertEquals("the event ends before it starts", (early as CoreException.Invalid).reason)
        invalid { a.core.createObject(g, null, event(dinner.copy(geo = Geo(91.0, 0.0)))) }
        syncAll(a, b)
        assertEquals(dinner, body<ObjectBody.Event>(b.core.readObject(g, ev)).v1)
        assertEquals(listOf(ev), ofType<ObjectBody.Event>(b, g).map { it.id })

        val later = dinner.copy(ends = dinner.ends + 3600 * 1000)
        b.core.editObject(g, ev, event(later))
        syncAll(b, a)
        assertEquals(later, body<ObjectBody.Event>(a.core.readObject(g, ev)).v1)

        // An edit that crosses start and end is invalid: refused here, never pushed.
        val crossing = failure { a.core.editObject(g, ev, event(later.copy(starts = later.ends + 1))) }
        assertEquals("the event ends before it starts", (crossing as CoreException.Invalid).reason)
        assertFalse(a.core.readObject(g, ev)!!.pending)
        val report = a.core.sync()
        assertTrue(report.invalid.isEmpty())
        b.core.sync()
        assertEquals(later, body<ObjectBody.Event>(b.core.readObject(g, ev)).v1)

        // A yearly all-day event: a birthday of someone not in the app.
        val birthday = Event("Mum", 40 * day, 41 * day, true, "", Geo(52.37, 4.9), true)
        val bd = a.core.createObject(g, null, event(birthday))
        syncAll(a, b)
        assertEquals(birthday, body<ObjectBody.Event>(b.core.readObject(g, bd)).v1)
        b.core.deleteObject(g, ev)
        syncAll(b, a)
        assertEquals(listOf(bd), ofType<ObjectBody.Event>(a, g).map { it.id })
    }

    @Test
    fun `F30 poll and vote`() = runBlocking {
        val s = scene("Polls")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        fun id() = UUID.randomUUID().toString()
        fun ballot(vararg answers: Pair<String, AnswerKind>): ObjectBody = ObjectBody.Vote(Vote(answers.map { Answer(it.first, it.second) }))
        fun votes(o: ObjectBody?) = (o as ObjectBody.Vote).v1.answers.map { it.optionId to it.answer }
        val (o1, o2) = id() to id()
        val choice = Poll("Where?", PollKind.CHOICE, listOf(PollOption(o1, "Pub", null, 1.0), PollOption(o2, "Club", null, 2.0)), false, null)
        val (d1, d2) = id() to id()
        val dates = Poll("When?", PollKind.DATES, listOf(PollOption(d1, "", 50 * day, 1.0), PollOption(d2, "", 51 * day, 2.0)), true, 49 * day)
        val poll = a.core.createObject(g, null, ObjectBody.Poll(choice))
        val datePoll = a.core.createObject(g, null, ObjectBody.Poll(dates))
        invalid { a.core.createObject(g, null, ObjectBody.Poll(dates.copy(options = listOf(PollOption(d1, "", null, 1.0))))) }
        invalid { a.core.createObject(g, null, ObjectBody.Poll(choice.copy(options = emptyList()))) }
        syncAll(a, b)
        assertEquals(choice, body<ObjectBody.Poll>(b.core.readObject(g, poll)).v1)
        assertEquals(dates, body<ObjectBody.Poll>(b.core.readObject(g, datePoll)).v1)
        assertEquals(listOf(poll, datePoll).sorted(), ofType<ObjectBody.Poll>(b, g).map { it.id }.sorted())

        // B votes: the vote's id is UUIDv5(poll, user); a changed vote is an edit.
        val vote = b.core.createObject(g, poll, ballot(o1 to AnswerKind.YES))
        assertEquals(uuidV5(poll, uuidBytes(s.userB)), vote)
        invalid { b.core.createObject(g, datePoll, ballot(d1 to AnswerKind.YES, d1 to AnswerKind.NO)) }
        syncAll(b, a)
        val seen = a.core.readObject(g, vote)!!
        assertEquals(poll, seen.parentId)
        assertEquals(s.userB, seen.author)
        assertEquals(listOf(o1 to AnswerKind.YES), votes(seen.body))
        assertEquals(vote, b.core.createObject(g, poll, ballot(o2 to AnswerKind.YES)))
        forbidden { a.core.editObject(g, vote, ballot()) }
        syncAll(b, a)
        assertEquals(listOf(o2 to AnswerKind.YES), votes(a.core.readObject(g, vote)?.body))
        assertEquals(1, ofType<ObjectBody.Vote>(a, g).count { it.parentId == poll })
        val aVote = a.core.createObject(g, poll, ballot(o1 to AnswerKind.MAYBE))
        assertEquals(uuidV5(poll, uuidBytes(s.userA)), aVote)

        // The author adds an option while B changes its vote offline: both land.
        val o3 = id()
        a.core.editObject(g, poll, ObjectBody.Poll(choice.copy(options = choice.options + PollOption(o3, "Home", null, 3.0))))
        b.core.editObject(g, vote, ballot(o1 to AnswerKind.NO, o2 to AnswerKind.YES))
        syncAll(a, b)
        syncAll(a, b)
        for (by in listOf(a, b)) {
            assertEquals(listOf(o1, o2, o3), body<ObjectBody.Poll>(by.core.readObject(g, poll)).v1.options.map { it.id })
            assertEquals(listOf(o1 to AnswerKind.NO, o2 to AnswerKind.YES), votes(by.core.readObject(g, vote)?.body))
            assertEquals(2, ofType<ObjectBody.Vote>(by, g).count { it.parentId == poll })
        }

        a.core.deleteObject(g, poll)
        syncAll(a, b)
        assertNull(b.core.readObject(g, vote))
        assertNull(b.core.readObject(g, aVote))
        assertEquals(listOf(datePoll), ofType<ObjectBody.Poll>(b, g).map { it.id })
    }

    @Test
    fun `F31 message`() = runBlocking {
        val s = scene("Chat")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        fun message(text: String, replyTo: String? = null): ObjectBody = ObjectBody.Message(Message(text, replyTo))
        val m1 = a.core.createObject(g, null, message("hi"))
        syncAll(a, b)
        val m2 = b.core.createObject(g, m1, message("hi back", m1))
        val ph = photo(b, g, m1)
        syncAll(b, a)
        val reply = a.core.readObject(g, m2)!!
        assertEquals(m1, reply.parentId)
        assertEquals(s.userB, reply.author)
        assertEquals(message("hi back", m1), reply.body)
        assertEquals(m1, a.core.readObject(g, ph)?.parentId)
        assertEquals(listOf(m1, m2).sorted(), ofType<ObjectBody.Message>(a, g).map { it.id }.sorted())
        val root = a.core.readObject(g, m1)!!
        assertNull(root.parentId)
        assertNull(body<ObjectBody.Message>(root).v1.replyTo)

        a.core.editObject(g, m1, message("hi, everyone"))
        syncAll(a, b)
        val edited = b.core.readObject(g, m1)!!
        assertEquals(s.userA, edited.author)
        assertEquals(message("hi, everyone"), edited.body)

        b.core.deleteObject(g, m2)
        syncAll(b, a)
        assertNull(a.core.readObject(g, m2))
        assertNotNull(a.core.readObject(g, ph))
        a.core.deleteObject(g, m1)
        syncAll(a, b)
        assertNull(b.core.readObject(g, ph))
        assertTrue(ofType<ObjectBody.Message>(b, g).isEmpty())
    }

    @Test
    fun `F32 venue`() = runBlocking {
        val s = scene("Venues")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        val pub = Venue("The Pub", VenueCategory.PUB, "1 High Street", Geo(52.37, 4.9), "https://pub.example", "quiet on Mondays")
        val v = a.core.createObject(g, null, ObjectBody.Venue(pub))
        invalid { a.core.createObject(g, null, ObjectBody.Venue(pub.copy(name = ""))) }
        syncAll(a, b)
        assertEquals(pub, body<ObjectBody.Venue>(b.core.readObject(g, v)).v1)
        assertEquals(listOf(v), ofType<ObjectBody.Venue>(b, g).map { it.id })
        val c = b.core.createObject(g, v, comment("good beer"))
        val r = b.core.createObject(g, v, reaction("🍺"))
        assertEquals(uuidV5(v, uuidBytes(s.userB)), r)
        syncAll(b, a)
        assertEquals(v, a.core.readObject(g, c)?.parentId)
        assertEquals(v, a.core.readObject(g, r)?.parentId)

        a.core.editObject(g, v, ObjectBody.Venue(pub.copy(notes = "quiet on Mondays, loud on Fridays", category = VenueCategory.BAR)))
        syncAll(a, b)
        val edited = body<ObjectBody.Venue>(b.core.readObject(g, v)).v1
        assertEquals("quiet on Mondays, loud on Fridays", edited.notes)
        assertEquals(VenueCategory.BAR, edited.category)
        assertEquals(pub.geo, edited.geo)

        a.core.deleteObject(g, v)
        syncAll(a, b)
        for (id in listOf(v, c, r)) assertNull(b.core.readObject(g, id))
    }

    @Test
    fun `F33 member profile`() = runBlocking {
        val s = scene("Profiles")
        val (a, b, g) = Triple(s.a, s.b, s.g)
        fun member(p: MemberProfile): ObjectBody = ObjectBody.MemberProfile(p)
        val mine = a.core.memberProfileId(g, s.userA)
        assertEquals(mine, b.core.memberProfileId(g, s.userA))
        assertEquals(uuidV5(g, uuidBytes(s.userA)), mine)
        val anna = MemberProfile("Anna", byteArrayOf(9, 9, 9), Birthday(5u, 17u, null))
        assertEquals(mine, a.core.createObject(g, null, member(anna)))
        invalid { a.core.createObject(g, null, member(anna.copy(birthday = Birthday(13u, 1u, null)))) }
        val bobs = b.core.createObject(g, null, member(MemberProfile("Bob", ByteArray(0), null)))
        assertEquals(a.core.memberProfileId(g, s.userB), bobs)
        syncAll(a, b)
        syncAll(a, b)
        assertSame(anna, body<ObjectBody.MemberProfile>(b.core.readObject(g, mine)).v1)
        val bob = a.core.readObject(g, bobs)!!
        assertEquals(s.userB, bob.author)
        assertSame(MemberProfile("Bob", ByteArray(0), null), body<ObjectBody.MemberProfile>(bob).v1)
        assertEquals(listOf(mine, bobs).sorted(), ofType<ObjectBody.MemberProfile>(a, g).map { it.id }.sorted())

        // Its user edits it; the other device sees the edit.
        val withYear = anna.copy(birthday = Birthday(5u, 17u, 1990u))
        a.core.editObject(g, mine, member(withYear))
        syncAll(a, b)
        assertSame(withYear, body<ObjectBody.MemberProfile>(b.core.readObject(g, mine)).v1)
        assertSame(withYear, body<ObjectBody.MemberProfile>(a.core.readObject(g, mine)).v1)
        // Another member's edit is refused.
        forbidden { b.core.editObject(g, mine, member(withYear.copy(displayName = "Not Anna"))) }
        syncAll(b, a)
        assertSame(withYear, body<ObjectBody.MemberProfile>(a.core.readObject(g, mine)).v1)
        b.core.deleteObject(g, bobs)
        syncAll(b, a)
        assertNull(a.core.readObject(g, bobs))
    }

    @Test
    fun `F34 invite secret`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Invites")
        assertTrue(ofType<ObjectBody.InviteSecret>(a, g).isEmpty())
        val link = invite(a, g)
        val secrets = ofType<ObjectBody.InviteSecret>(a, g)
        assertEquals(1, secrets.size)
        val secret = body<ObjectBody.InviteSecret>(secrets[0])
        assertTrue(Regex("^[0-9a-f-]{36}$").matches(secret.v1.inviteId))
        assertEquals(16, secret.v1.secret.size)
        assertEquals(userA, secrets[0].author)
        assertFalse(secrets[0].pending)
        assertNull(secrets[0].parentId)
        // Every holder reads it, so any of them can verify a joiner; the
        // joiner itself is verified through it.
        b.core.join(link)
        val pending = a.core.pendingKeyRequests().filter { it.groupId == g }
        assertEquals(true, pending[0].inviteVerified)
        a.core.approveKeyRequest(pending[0].requestId)
        b.core.sync()
        val seen = b.core.readObject(g, secrets[0].id)!!
        assertEquals(userA, seen.author)
        assertSame(secret, seen.body)
        // Append-only: an edit is refused, the author's too.
        forbidden { a.core.editObject(g, secrets[0].id, secret) }
        forbidden { b.core.editObject(g, secrets[0].id, secret) }
        assertFalse(a.core.readObject(g, secrets[0].id)!!.pending)
        // Its delete, like any object's, is seen by the other device.
        a.core.deleteObject(g, secrets[0].id)
        syncAll(a, b)
        assertTrue(ofType<ObjectBody.InviteSecret>(b, g).isEmpty())
    }

    @Test
    @Ignore("03-testing.md: a shell skips F35 until the in-memory server can hand out a newer schema version; the core's conformance vectors cover it")
    fun `F35 unknown field`() {
    }
}
