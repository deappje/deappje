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
import com.deappje.android.model.ExpenseForm
import com.deappje.android.model.GroupPage
import com.deappje.android.model.PollForm
import com.deappje.android.model.addItem
import com.deappje.android.model.addSettlement
import com.deappje.android.model.archivePool
import com.deappje.android.model.comment
import com.deappje.android.model.createAlbum
import com.deappje.android.model.createList
import com.deappje.android.model.deleteAlbum
import com.deappje.android.model.createPoll
import com.deappje.android.model.createPool
import com.deappje.android.model.follow
import com.deappje.android.model.openPool
import com.deappje.android.model.post
import com.deappje.android.model.react
import com.deappje.android.model.saveExpense
import com.deappje.android.model.saveProfile
import com.deappje.android.model.sendMessage
import com.deappje.android.model.settleUp
import com.deappje.android.model.showMoreTimeline
import com.deappje.android.model.showPage
import com.deappje.android.model.showSection
import com.deappje.android.model.split
import com.deappje.android.model.toggleItem
import com.deappje.android.model.vote
import com.deappje.android.newGroup
import java.time.LocalDate
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.AnswerKind
import uniffi.deappje_core.Expense
import uniffi.deappje_core.ExpenseKind
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Participant
import uniffi.deappje_core.Photo
import uniffi.deappje_core.Poll
import uniffi.deappje_core.PollKind
import uniffi.deappje_core.PollOption
import uniffi.deappje_core.Post
import uniffi.deappje_core.ReactionCount
import uniffi.deappje_core.Split
import uniffi.deappje_core.TimelineKind
import uniffi.deappje_core.splitExpense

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

    @Test
    fun `F72 balances - shares, balances and settle up as the core derives them, archiving when it says so`() = runBlocking {
        val s = scene("Money", Section.Money)
        val (userA, userB) = s.a.userId to s.b.userId
        val date = LocalDate.of(2026, 11, 10)
        s.appA.createPool("Trip")
        val pool = s.groupA().pools.last().id
        s.appA.openPool(pool)
        val both = listOf(userA to 0L, userB to 0L)

        // The form shows the shares the core would give, before anything is written; none for a form without participants.
        val equal = ExpenseForm("dinner", 10_001, "EUR", userA, both, Split.EQUAL, date = date)
        val asExpense = Expense(10_001, "EUR", userA, both.map { Participant(it.first, it.second) }, Split.EQUAL, ExpenseKind.EXPENSE, "dinner", date.toEpochDay() * 86_400_000)
        assertEquals(splitExpense(asExpense).map { it.userId to it.amount }, s.appA.split(equal).map { it.userId to it.amount })
        assertEquals(10_001L, s.appA.split(equal).sumOf { it.amount })
        assertTrue(s.appA.split(equal.copy(participants = emptyList())).isEmpty())
        assertTrue(s.appA.split(equal.copy(split = Split.EXACT, participants = listOf(userA to 1L, userB to 1L))).isEmpty())
        assertTrue(s.groupA().pool!!.expenses.isEmpty())

        // An equal expense of 100.01 for two, one by weights 1:2 and one in exact amounts.
        s.appA.saveExpense(pool, null, equal)
        s.appA.saveExpense(pool, null, ExpenseForm("taxi", 3_000, "EUR", userB, listOf(userA to 1L, userB to 2L), Split.WEIGHTS, date = date))
        s.appA.saveExpense(pool, null, ExpenseForm("wine", 2_500, "EUR", userA, listOf(userA to 1_000L, userB to 1_500L), Split.EXACT, date = date))
        s.appB.refresh()
        s.appB.openPool(pool)

        // Each expense shows what each bears, from the core: the odd cent of the equal one goes to the lower user id.
        val dinner = s.groupA().pool!!.expenses.first { it.description == "dinner" }
        assertEquals(s.a.core.expenseShares(s.g, dinner.id).map { it.userId to it.amount }, dinner.owes.map { it.userId to it.amount })
        assertEquals(s.appA.split(equal).map { it.amount }, dinner.owes.map { it.amount })
        assertEquals(mapOf(minOf(userA, userB) to 5_001L, maxOf(userA, userB) to 5_000L), dinner.owes.associate { it.userId to it.amount })
        assertEquals(listOf(1_000L, 2_000L), s.groupA().pool!!.expenses.first { it.description == "taxi" }.owes.map { it.amount })

        // The pool's balances are the core's, the same on both phones: the total, each one's standing, the payments that settle it.
        val derived = s.a.core.balances(s.g, pool)!!.currencies.single()
        val shown = s.groupA().pool!!.currencies.single()
        assertEquals(listOf("EUR", derived.total), listOf(shown.currency, shown.total))
        assertEquals(derived.balances.map { listOf(it.userId, it.paid, it.share, it.sent, it.received, it.net) }, shown.balances.map { listOf(it.userId, it.paid, it.share, it.sent, it.received, it.net) })
        assertEquals(derived.settleUp.map { Triple(it.from, it.to, it.amount) }, shown.settleUp.map { Triple(it.from, it.to, it.amount) })
        assertEquals(15_501L, shown.total)
        assertEquals(0L, shown.balances.sumOf { it.net })
        assertEquals(s.groupA().pool!!.currencies, s.groupB().pool!!.currencies)
        assertFalse(s.groupA().pool!!.settled)
        assertFalse(s.groupA().pool!!.archivable)
        // The pools are listed in the core's order, the general pool first.
        assertEquals(s.a.core.poolBalances(s.g).map { it.poolId }, s.groupA().pools.filter { it.created }.map { it.id })

        // Settle up writes the payments the core names; then the pool is settled on both phones, and may be archived.
        val proposed = shown.settleUp.single()
        s.appB.settleUp(pool, "EUR")
        val written = s.groupB().pool!!.settlements.single()
        assertEquals(listOf(proposed.from, proposed.to, proposed.amount, "EUR"), listOf(written.from, written.to, written.amount, written.currency))
        s.appA.refresh()
        for (group in listOf(s.groupA(), s.groupB())) {
            assertTrue(group.pool!!.settled)
            assertTrue(group.pool!!.archivable)
            assertTrue(group.pool!!.currencies.single().settleUp.isEmpty())
            assertTrue(group.pool!!.currencies.single().balances.all { it.net == 0L })
        }
        // Settling again writes nothing: there is nothing left to propose.
        s.appA.settleUp(pool, "EUR")
        assertEquals(1, s.groupA().pool!!.settlements.size)

        // The general pool is never archivable; an archived pool sorts last, and a new expense in it makes it unsettled again.
        s.appA.saveExpense(s.groupA().pools.first().id, null, ExpenseForm("bread", 300, "EUR", userA, both, date = date))
        s.appB.addSettlement(s.groupA().pools.first().id, userB, userA, 150, "EUR", date)
        s.appA.refresh()
        assertEquals(listOf(true, true, false), s.groupA().pools.first().let { listOf(it.general, it.settled, it.archivable) })
        s.appA.createPool("Later")
        s.appA.archivePool(pool, true)
        assertEquals(listOf("General", "Later", "Trip"), s.groupA().pools.map { it.title })
        assertFalse(s.groupA().pools.last().archivable)
        s.appA.saveExpense(pool, null, ExpenseForm("one more", 400, "EUR", userA, both, date = date))
        assertFalse(s.groupA().pools.last().settled)
        assertEquals(s.a.core.balances(s.g, pool)!!.currencies.single().settleUp.map { it.amount }, s.groupA().pools.last().currencies.single().settleUp.map { it.amount })
    }

    @Test
    fun `F73 poll tallies - the counts, the reader's own answer and the lead as the core tallies them`() = runBlocking {
        val s = scene("Polls", Section.Polls)
        val day = 86_400_000L
        // A choice poll whose options are out of order in the value, and a dates poll.
        val (pub, club) = "10000000-0000-4000-8000-0000000000c1" to "10000000-0000-4000-8000-0000000000c2"
        val choice = s.a.core.createObject(s.g, null, ObjectBody.Poll(Poll("Where?", PollKind.CHOICE, listOf(PollOption(club, "Club", null, 2.0), PollOption(pub, "Pub", null, 1.0)), false, null)))
        s.appA.createPoll(PollForm("When?", PollKind.DATES, slotsMs = listOf(50 * day, 51 * day), multi = true))
        s.appA.refresh()
        s.appB.refresh()
        fun row(app: AppModel, id: String) = app.state.value.group!!.polls.first { it.id == id }
        val dates = s.groupA().polls.first { it.kind == PollKind.DATES }.id

        // Before a vote: the options in their order, no counts, nobody in the lead.
        assertEquals(listOf("Pub", "Club"), row(s.appA, choice).options.map { it.text })
        assertEquals(0, row(s.appA, choice).voters)
        assertTrue(row(s.appA, choice).options.none { it.leading || it.yes > 0 })

        // A and B vote for different options: the same counts on both, each one's own answer, a tie names both.
        s.appA.vote(choice, pub)
        s.appB.vote(choice, club)
        s.appA.refresh()
        for (app in listOf(s.appA, s.appB)) {
            val tally = (if (app === s.appA) s.a else s.b).core.pollTally(s.g, choice)!!
            val shown = row(app, choice)
            assertEquals(tally.options.map { listOf(it.optionId, it.yes.toInt(), it.maybe.toInt(), it.no.toInt(), it.mine) }, shown.options.map { listOf(it.id, it.yes, it.maybe, it.no, it.mine) })
            assertEquals(tally.leading.toSet(), shown.options.filter { it.leading }.map { it.id }.toSet())
            assertEquals(listOf(tally.voters.toInt(), tally.voted, tally.closed), listOf(shown.voters, shown.voted, shown.closed))
            assertTrue(shown.options.all { it.yes + it.maybe + it.no == shown.voters })
        }
        assertEquals(listOf(1 to true, 1 to true), row(s.appA, choice).options.map { it.yes to it.leading })
        assertEquals(listOf(AnswerKind.YES, AnswerKind.NO), row(s.appA, choice).options.map { it.mine })
        assertEquals(listOf(AnswerKind.NO, AnswerKind.YES), row(s.appB, choice).options.map { it.mine })
        assertEquals(2, row(s.appA, choice).voters)

        // Voting again changes the tally and not how many voted: B comes over to the pub.
        s.appB.vote(choice, pub)
        s.appA.refresh()
        assertEquals(listOf(2 to true, 0 to false), row(s.appA, choice).options.map { it.yes to it.leading })
        assertEquals(2, row(s.appA, choice).voters)
        // Who said yes is named, by the names the members gave themselves.
        s.appB.saveProfile("Bob", null)
        s.appA.refresh()
        assertTrue(row(s.appA, choice).options[0].yesNames.contains("Bob"))

        // The dates poll leads by yes, then by maybe.
        val slots = row(s.appA, dates).options.map { it.id }
        s.appA.vote(dates, slots[0], AnswerKind.YES)
        s.appA.vote(dates, slots[1], AnswerKind.YES)
        s.appB.vote(dates, slots[0], AnswerKind.YES)
        s.appB.vote(dates, slots[1], AnswerKind.MAYBE)
        s.appA.refresh()
        assertEquals(listOf(Triple(2, 0, true), Triple(1, 1, false)), row(s.appA, dates).options.map { Triple(it.yes, it.maybe, it.leading) })
        assertEquals(s.a.core.pollTally(s.g, dates)!!.leading, row(s.appA, dates).options.filter { it.leading }.map { it.id })
        assertEquals(listOf("Bob"), row(s.appA, dates).options[1].maybeNames)

        // Closed follows the phone's clock past the closing time: no answer is taken in the screen any more.
        s.appA.createPoll(PollForm("Quick?", choices = listOf("Yes", "No"), closesAtMs = world.clock.nowMs() + 60_000))
        val quick = s.groupA().polls.first().id
        assertFalse(row(s.appA, quick).closed)
        world.clock.advance(120_000)
        s.appA.refresh()
        assertTrue(row(s.appA, quick).closed)
        assertEquals(s.a.core.pollTally(s.g, quick)!!.closed, row(s.appA, quick).closed)
    }

    @Test
    fun `F74 unread - what is new per section and per group as the core counts it, a section shown is seen`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        fun unread(app: AppModel) = app.state.value.groups.first { it.view.id == g }.unread
        // After joining, nothing is unread: history is not news.
        assertEquals(0 to 0, unread(appA) to unread(appB))

        // A posts and sends two messages: nothing unread on A; on B the groups list says three.
        appA.open(Screen.Group(g))
        appA.post("news")
        appA.showSection(Section.Chat)
        appA.sendMessage("one")
        appA.sendMessage("two")
        appA.showSection(Section.Timeline)
        assertEquals(0, unread(appA))
        assertTrue(appA.state.value.group!!.unread.isEmpty())
        appB.refresh()
        assertEquals(b.core.unreadCounts().first { it.groupId == g }.total.toInt(), unread(appB))
        assertEquals(3, unread(appB))

        // B opens the group on its timeline: the timeline is seen, the chat still counts two, as the core has it.
        appB.open(Screen.Group(g))
        assertEquals(mapOf(Section.Chat to 2), appB.state.value.group!!.unread)
        assertEquals(b.core.unread(g).sections.filter { it.count > 0u }.map { it.count.toInt() }, appB.state.value.group!!.unread.values.toList())
        assertEquals(2, unread(appB))
        // Showing the chat marks it seen, and that holds when the app is opened again.
        appB.showSection(Section.Chat)
        assertTrue(appB.state.value.group!!.unread.isEmpty())
        assertEquals(0, unread(appB))
        val reopened = app(world.phone(userB, b.kept))
        assertEquals(0, reopened.state.value.groups.first { it.view.id == g }.unread)

        // A comment under the post counts in the timeline, a reaction does not; what arrives in the section on the screen is seen as it comes.
        appA.comment(appA.state.value.group!!.posts.single().id, "and more")
        appA.react(appA.state.value.group!!.posts.single().id, "👍")
        appB.refresh()
        assertEquals(mapOf(Section.Timeline to 1), appB.state.value.group!!.unread)
        appA.showSection(Section.Chat)
        appA.sendMessage("three")
        appB.refresh()
        assertEquals(mapOf(Section.Timeline to 1), appB.state.value.group!!.unread)

        // With the app out of view, a sync marks nothing seen: a push that wakes the phone is not a look at the screen.
        appB.shown(false)
        appA.sendMessage("four")
        appB.refresh()
        assertEquals(mapOf(Section.Timeline to 1, Section.Chat to 1), appB.state.value.group!!.unread)
        assertEquals(2, unread(appB))
        appB.shown(true)
        appB.refresh()
        assertEquals(mapOf(Section.Timeline to 1), appB.state.value.group!!.unread)

        // On a page beside the sections nothing is being shown: the members page marks nothing.
        appB.showPage(GroupPage.Members)
        appA.sendMessage("five")
        appB.refresh()
        assertEquals(mapOf(Section.Timeline to 1, Section.Chat to 1), appB.state.value.group!!.unread)
        // Back on the groups list the group says two; opening its timeline leaves the chat's one.
        appB.open(Screen.Groups)
        assertEquals(2, unread(appB))
        appB.open(Screen.Group(g))
        assertEquals(mapOf(Section.Chat to 1), appB.state.value.group!!.unread)

        // B's todo item ticked by A is unread in the lists on B, and not on A.
        appB.createList("Shopping")
        val list = appB.state.value.group!!.lists.single().id
        appB.addItem(list, "milk")
        appA.refresh()
        appA.showSection(Section.Lists)
        appA.toggleItem(appA.state.value.group!!.lists.single().items.single().id)
        appB.refresh()
        assertEquals(1, appB.state.value.group!!.unread[Section.Lists])
        assertNull(appA.state.value.group!!.unread[Section.Lists])
    }
}
