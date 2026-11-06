package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.Phone
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.body
import com.deappje.android.model.Amounts
import com.deappje.android.model.AppModel
import com.deappje.android.model.ExpenseForm
import com.deappje.android.model.PollForm
import com.deappje.android.model.Picked
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.addSettlement
import com.deappje.android.model.addTicketShare
import com.deappje.android.model.archivePool
import com.deappje.android.model.back
import com.deappje.android.model.closeFile
import com.deappje.android.model.createPoll
import com.deappje.android.model.createPool
import com.deappje.android.model.deletePoll
import com.deappje.android.model.deleteSettlement
import com.deappje.android.model.dayOf
import com.deappje.android.model.openPool
import com.deappje.android.model.openTicketFile
import com.deappje.android.model.saveExpense
import com.deappje.android.model.setShareStatus
import com.deappje.android.model.showSection
import com.deappje.android.model.transferShare
import com.deappje.android.model.vote
import com.deappje.android.newGroup
import com.deappje.android.ofType
import java.time.LocalDate
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.AnswerKind
import uniffi.deappje_core.ExpenseKind
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.PollKind
import uniffi.deappje_core.ShareStatus
import uniffi.deappje_core.Split

/** Feature suite, "Screens": polls and money, without the tally and the balances, which are the core's. */
class PollsMoneyFeatureTest : HostCoreTest() {
    private val world = World(23)
    private val day = 24L * 60 * 60 * 1000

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
    fun `F82 polls - a choice poll and a dates poll, voting shows one's own answer, voting again changes it and adds none`() = runBlocking {
        val s = scene("Polls", Section.Polls)
        // A form that asks nothing, or offers no choice, is refused before anything is written.
        assertEquals("The poll needs a question.", PollForm(" ", choices = listOf("a", "b")).problem)
        assertEquals("A poll needs two choices or more.", PollForm("Where?", choices = listOf("Pub", " ")).problem)
        assertEquals("A date poll needs two dates or more.", PollForm("When?", PollKind.DATES, slotsMs = listOf(day, day)).problem)
        s.appA.createPoll(PollForm("Where?", choices = listOf("Pub")))
        assertEquals("A poll needs two choices or more.", s.appA.state.value.notice)
        assertTrue(s.groupA().polls.isEmpty())
        s.appA.dismissNotice()

        // A choice poll and a dates poll: newest first, the options in the order given, the dates in theirs.
        s.appA.createPoll(PollForm("Where?", choices = listOf(" Pub ", "Club", "")))
        s.appA.createPoll(PollForm("When?", PollKind.DATES, slotsMs = listOf(51 * day, 50 * day), multi = true))
        assertEquals(listOf("When?", "Where?"), s.groupA().polls.map { it.question })
        val where = s.groupA().polls[1]
        val whenPoll = s.groupA().polls[0]
        assertEquals(PollKind.CHOICE to listOf("Pub", "Club"), where.kind to where.options.map { it.text })
        assertEquals(PollKind.DATES to listOf(50 * day, 51 * day), whenPoll.kind to whenPoll.options.map { it.slotMs })
        assertTrue(where.own)
        assertFalse(where.voted || where.closed)
        s.appB.refresh()
        fun mine(app: AppModel, poll: String) = app.state.value.group!!.polls.first { it.id == poll }.options.map { it.mine }
        fun votes(by: Phone, poll: String) = runBlocking { ofType<ObjectBody.Vote>(by, s.g).filter { it.parentId == poll } }

        // Voting shows one's own answer (an option left unanswered is one's no, as the core counts it); who has not voted has none.
        s.appB.vote(where.id, where.options[0].id)
        assertEquals(listOf(AnswerKind.YES, AnswerKind.NO), mine(s.appB, where.id))
        assertTrue(s.groupB().polls.first { it.id == where.id }.voted)
        s.appA.refresh()
        assertEquals(listOf(null, null), mine(s.appA, where.id))
        assertFalse(s.groupA().polls.first { it.id == where.id }.voted)

        // Voting again changes it and adds none: still one vote of B's, now the other choice.
        s.appB.vote(where.id, where.options[1].id)
        assertEquals(listOf(AnswerKind.NO, AnswerKind.YES), mine(s.appB, where.id))
        assertEquals(1, votes(s.b, where.id).size)
        // A's own vote is a second object, beside B's.
        s.appA.vote(where.id, where.options[0].id)
        assertEquals(listOf(AnswerKind.YES, AnswerKind.NO), mine(s.appA, where.id))
        assertEquals(2, votes(s.a, where.id).size)
        s.appB.refresh()
        assertEquals(listOf(AnswerKind.NO, AnswerKind.YES), mine(s.appB, where.id))

        // A dates poll: each slot has its own answer; changing one leaves the other.
        s.appB.vote(whenPoll.id, whenPoll.options[0].id, AnswerKind.YES)
        s.appB.vote(whenPoll.id, whenPoll.options[1].id, AnswerKind.MAYBE)
        assertEquals(listOf(AnswerKind.YES, AnswerKind.MAYBE), mine(s.appB, whenPoll.id))
        s.appB.vote(whenPoll.id, whenPoll.options[0].id, AnswerKind.NO)
        assertEquals(listOf(AnswerKind.NO, AnswerKind.MAYBE), mine(s.appB, whenPoll.id))
        assertEquals(1, votes(s.b, whenPoll.id).size)

        // Where several may be yes, a choice is ticked and unticked on its own.
        s.appA.createPoll(PollForm("Bring what?", choices = listOf("Wine", "Bread", "Cheese"), multi = true))
        val bring = s.groupA().polls.first()
        s.appA.vote(bring.id, bring.options[0].id)
        s.appA.vote(bring.id, bring.options[2].id)
        assertEquals(listOf(AnswerKind.YES, AnswerKind.NO, AnswerKind.YES), mine(s.appA, bring.id))
        s.appA.vote(bring.id, bring.options[0].id)
        assertEquals(listOf(AnswerKind.NO, AnswerKind.NO, AnswerKind.YES), mine(s.appA, bring.id))
        assertEquals(1, votes(s.a, bring.id).size)

        // A poll past its closing time says so.
        s.appA.createPoll(PollForm("Too late?", choices = listOf("Yes", "No"), closesAtMs = 1))
        assertTrue(s.groupA().polls.first().closed)

        // Deleting a poll takes its votes along, on the other phone too.
        s.appA.deletePoll(where.id)
        assertFalse(s.groupA().polls.any { it.id == where.id })
        s.appB.refresh()
        assertFalse(s.groupB().polls.any { it.id == where.id })
        assertTrue(votes(s.b, where.id).isEmpty())
    }

    @Test
    fun `F83 money - the pools with the general pool first, an expense in each split, a settlement, an edit of a settlement is not offered`() = runBlocking {
        val s = scene("Money", Section.Money)
        val (userA, userB) = s.a.userId to s.b.userId
        val date = LocalDate.of(2026, 12, 10)
        // The pools: the general pool first, there before anyone needed it; then the others as the core orders them, oldest first.
        s.appA.createPool("Ski trip")
        s.appA.createPool("Dinners")
        assertEquals(listOf("General", "Ski trip", "Dinners"), s.groupA().pools.map { it.title })
        val general = s.groupA().pools[0]
        assertTrue(general.general)
        assertFalse(general.created)
        assertNull(s.a.core.readObject(s.g, general.id))

        // An expense in each split. The first one in the general pool makes the pool.
        s.appA.openPool(general.id)
        val both = listOf(userA to 0L, userB to 0L)
        s.appA.saveExpense(general.id, null, ExpenseForm(" dinner ", 3000, "eur", userA, both, Split.EQUAL, date = date))
        assertNull(s.appA.state.value.notice)
        assertTrue(s.groupA().pool!!.created)
        s.appA.saveExpense(general.id, null, ExpenseForm("taxi", 1800, "EUR", userB, listOf(userA to 1L, userB to 2L), Split.WEIGHTS, date = date.plusDays(1)))
        s.appA.saveExpense(general.id, null, ExpenseForm("groceries", 2550, "EUR", userA, listOf(userA to 1000L, userB to 1550L), Split.EXACT, date = date.plusDays(2)))
        fun expenses(app: AppModel) = app.state.value.group!!.pool!!.expenses
        // Newest day first.
        assertEquals(listOf("groceries", "taxi", "dinner"), expenses(s.appA).map { it.description })
        assertEquals(listOf(Split.EXACT, Split.WEIGHTS, Split.EQUAL), expenses(s.appA).map { it.split })
        val dinner = expenses(s.appA).last()
        assertEquals(3000L to "EUR", dinner.amount to dinner.currency)
        assertEquals(userA, dinner.paidBy)
        assertEquals(listOf(userA to 0L, userB to 0L), dinner.participants.map { it.userId to it.share })
        assertEquals(date, dayOf(dinner.dateMs))
        assertEquals(listOf(userA to 1000L, userB to 1550L), expenses(s.appA)[0].participants.map { it.userId to it.share })
        assertEquals(listOf(1L, 2L), expenses(s.appA)[1].participants.map { it.share })
        // Exact amounts that do not add up are refused by the core, with its reason, and nothing is written.
        s.appA.saveExpense(general.id, null, ExpenseForm("wrong", 2000, "EUR", userA, listOf(userA to 500L, userB to 500L), Split.EXACT, date = date))
        assertEquals("the exact shares do not sum to the amount", s.appA.state.value.notice)
        assertEquals(3, expenses(s.appA).size)
        s.appA.dismissNotice()

        // The other phone opens the same pool and sees the same.
        s.appB.refresh()
        s.appB.openPool(general.id)
        assertEquals(expenses(s.appA), expenses(s.appB))
        // An expense is anyone's to correct: B changes the amount.
        assertTrue(dinner.editable)
        s.appB.saveExpense(general.id, dinner.id, ExpenseForm("dinner", 3600, "EUR", userA, both, Split.EQUAL, date = date))
        s.appA.refresh()
        assertEquals(3600L, expenses(s.appA).last().amount)

        // A settlement: B paid A back. It is listed, and an edit of it is not offered; undoing it is deleting it.
        s.appB.addSettlement(general.id, userB, userA, 1800, "EUR", date.plusDays(3))
        val settlement = s.groupB().pool!!.settlements.single()
        assertEquals(listOf(userB, userA), listOf(settlement.from, settlement.to))
        assertEquals(1800L to "EUR", settlement.amount to settlement.currency)
        assertFalse(settlement.editable)
        s.appA.refresh()
        assertEquals(listOf(settlement), s.groupA().pool!!.settlements)
        s.appA.deleteSettlement(settlement.id)
        assertTrue(s.groupA().pool!!.settlements.isEmpty())
        // A settlement between one person is refused by the core.
        s.appA.addSettlement(general.id, userA, userA, 100, "EUR", date)
        assertEquals("a settlement is between two people", s.appA.state.value.notice)
        s.appA.dismissNotice()

        // Tickets: an equal split with a share and its file per person.
        val pdf = ByteArray(300) { ((it * 13) % 256).toByte() }
        s.appA.saveExpense(general.id, null, ExpenseForm("concert", 9000, "EUR", userA, listOf(userA to 0L), kind = ExpenseKind.TICKET, date = date.plusDays(5)))
        val concert = expenses(s.appA).first()
        assertEquals(ExpenseKind.TICKET, concert.kind)
        s.appA.addTicketShare(concert.id, userA, file = Picked(pdf, "ticket-row-12.pdf", "application/pdf"))
        s.appA.addTicketShare(concert.id, null, "Bob's cousin")
        fun shares(app: AppModel) = app.state.value.group!!.pool!!.expenses.first { it.id == concert.id }.shares
        assertEquals(listOf(true to ShareStatus.HELD, false to ShareStatus.HELD), shares(s.appA).map { it.mine to it.status })
        assertEquals("Bob's cousin", shares(s.appA)[1].holder)
        assertTrue(world.server.hasBlob("g/${s.g}/o/${shares(s.appA)[0].id}/file"))
        // The ticket goes to B: the holder changes, and with it the expense's participants.
        s.appA.transferShare(shares(s.appA)[0].id, userB)
        assertEquals(listOf(userB), expenses(s.appA).first().participants.map { it.userId })
        s.appB.refresh()
        assertEquals(listOf(true, false), shares(s.appB).map { it.mine })
        // B opens the file the core decrypts, and marks the ticket used at the gate.
        s.appB.openTicketFile(shares(s.appB)[0].id)
        assertArrayEquals(pdf, s.groupB().openFile!!.bytes)
        // The file is handed to a viewer under the name and the kind its reference carries.
        assertEquals("ticket-row-12.pdf" to "application/pdf", s.groupB().openFile!!.let { it.name to it.mediaType })
        assertEquals("ticket-row-12.pdf", shares(s.appB)[0].file!!.name)
        s.appB.closeFile()
        assertNull(s.groupB().openFile)
        // Once opened it is on B's phone: at a gate with no network the ticket still opens.
        world.server.setOffline(true)
        s.appB.openTicketFile(shares(s.appB)[0].id)
        assertArrayEquals(pdf, s.groupB().openFile!!.bytes)
        s.appB.closeFile()
        world.server.setOffline(false)
        s.appB.refresh()
        s.appB.setShareStatus(shares(s.appB)[0].id, ShareStatus.USED)
        s.appA.refresh()
        assertEquals(ShareStatus.USED, shares(s.appA)[0].status)

        // Archived pools go last; back leaves the pool, then the group.
        s.appA.archivePool(s.groupA().pools[1].id, true)
        assertEquals(listOf("General", "Dinners", "Ski trip"), s.groupA().pools.map { it.title })
        assertEquals(listOf(false, false, true), s.groupA().pools.map { it.archived })
        s.appA.back()
        assertNull(s.groupA().openPool)
        assertEquals(Section.Money, s.groupA().section)
        assertEquals(4, ofType<ObjectBody.Expense>(s.b, s.g).size)
        assertEquals("General", body<ObjectBody.ExpensePool>(s.b.core.readObject(s.g, general.id)).v1.title)
    }

    @Test
    fun `F83 amounts as they are written`() {
        assertEquals("12.50 EUR", Amounts.format(1250, "EUR"))
        assertEquals("0.05 EUR", Amounts.format(5, "EUR"))
        assertEquals("1250 JPY", Amounts.format(1250, "JPY"))
        assertEquals(1250L, Amounts.parse("12.50", "EUR"))
        assertEquals(1250L, Amounts.parse(" 12,5 ", "EUR"))
        assertEquals(1200L, Amounts.parse("12", "EUR"))
        assertEquals(12L, Amounts.parse("12", "JPY"))
        // No amount, not positive, or finer than the currency goes.
        assertEquals(listOf(null, null, null, null, null), listOf("", "abc", "0", "-3", "1.005").map { Amounts.parse(it, "EUR") })
        assertNull(Amounts.parse("1.5", "JPY"))
    }
}
