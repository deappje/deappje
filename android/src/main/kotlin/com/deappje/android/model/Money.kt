package com.deappje.android.model

import java.math.BigDecimal
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Currency
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.Expense
import uniffi.deappje_core.ExpenseKind
import uniffi.deappje_core.ExpensePool
import uniffi.deappje_core.FileRef
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Participant
import uniffi.deappje_core.Settlement
import uniffi.deappje_core.ShareStatus
import uniffi.deappje_core.Split
import uniffi.deappje_core.TicketShare
import uniffi.deappje_core.Uuid

/** Who an expense is split among, with the weight or the exact amount the split needs. */
data class ParticipantRow(val userId: Uuid, val name: String, val share: Long)

/** The ticket of one participant of a ticket expense. */
data class TicketShareRow(
    val id: Uuid,
    val holderUserId: Uuid?,
    /** The holder as the screen names them: a member's name, or the plus-one's. */
    val holder: String,
    val status: ShareStatus,
    val file: FileRef?,
    /** Whether the reader holds it. */
    val mine: Boolean,
    val pending: Boolean,
)

/** An expense in a pool. What each owes is the core's balance derivation and comes with it. */
data class ExpenseRow(
    val id: Uuid,
    val description: String,
    /** In minor units of the currency. */
    val amount: Long,
    val currency: String,
    val paidBy: Uuid,
    val paidByName: String,
    val participants: List<ParticipantRow>,
    val split: Split,
    val kind: ExpenseKind,
    val dateMs: Long,
    val shares: List<TicketShareRow>,
    val pending: Boolean,
) {
    /** An expense is anyone's to correct. */
    val editable: Boolean get() = true
}

/** A payment made outside the app, recorded. */
data class SettlementRow(
    val id: Uuid,
    val from: Uuid,
    val fromName: String,
    val to: Uuid,
    val toName: String,
    val amount: Long,
    val currency: String,
    val dateMs: Long,
    val pending: Boolean,
) {
    /** A settlement is append-only: undoing one is deleting it. */
    val editable: Boolean get() = false
}

/** A pool of expenses, settled on its own. */
data class PoolRow(
    val id: Uuid,
    val title: String,
    val archived: Boolean,
    /** The group's general pool: always there, first, and created with its first expense. */
    val general: Boolean,
    /** Whether the pool's object exists yet; the general pool is listed before it does. */
    val created: Boolean,
    val expenses: List<ExpenseRow>,
    val settlements: List<SettlementRow>,
    val pending: Boolean,
)

/** The name the general pool gets when this phone is the first to need it. */
const val GENERAL_POOL_TITLE = "General"

/** The group's pools: the general pool first, then the others by title, archived ones last. */
internal fun pools(held: Held, generalId: Uuid): List<PoolRow> {
    val rows = held.objects.mapNotNull { o ->
        (o.body as? ObjectBody.ExpensePool)?.v1?.let { pool ->
            PoolRow(o.id, pool.title.ifBlank { GENERAL_POOL_TITLE }, pool.archived, o.id == generalId, true, expenses(held, o.id), settlements(held, o.id), o.pending)
        }
    }
    val general = rows.firstOrNull { it.general } ?: PoolRow(generalId, GENERAL_POOL_TITLE, false, true, false, emptyList(), emptyList(), false)
    return listOf(general) + rows.filter { !it.general }.sortedWith(compareBy({ it.archived }, { it.title.lowercase() }))
}

/** A pool's expenses, newest day first. */
private fun expenses(held: Held, pool: Uuid): List<ExpenseRow> = held.under(pool)
    .mapNotNull { o ->
        (o.body as? ObjectBody.Expense)?.v1?.let { e ->
            ExpenseRow(
                o.id, e.description, e.amount, e.currency, e.paidBy, held.name(e.paidBy),
                e.participants.map { ParticipantRow(it.userId, held.name(it.userId), it.share) },
                e.split, e.kind, e.date, shares(held, o.id), o.pending,
            ) to o.authoredAtMs
        }
    }
    .sortedWith(compareByDescending<Pair<ExpenseRow, Long>> { it.first.dateMs }.thenByDescending { it.second })
    .map { it.first }

private fun shares(held: Held, expense: Uuid): List<TicketShareRow> = held.under(expense)
    .mapNotNull { o ->
        (o.body as? ObjectBody.TicketShare)?.v1?.let { s ->
            val holder = s.holderUserId?.let(held::name) ?: s.holderName
            TicketShareRow(o.id, s.holderUserId, holder, s.status, s.file, s.holderUserId != null && s.holderUserId == held.me, o.pending) to o.authoredAtMs
        }
    }
    .sortedBy { it.second }
    .map { it.first }

/** A pool's settlements, newest day first. */
private fun settlements(held: Held, pool: Uuid): List<SettlementRow> = held.under(pool)
    .mapNotNull { o ->
        (o.body as? ObjectBody.Settlement)?.v1?.let { s ->
            SettlementRow(o.id, s.from, held.name(s.from), s.to, held.name(s.to), s.amount, s.currency, s.date, o.pending) to o.authoredAtMs
        }
    }
    .sortedWith(compareByDescending<Pair<SettlementRow, Long>> { it.first.dateMs }.thenByDescending { it.second })
    .map { it.first }

/** Amounts as people write them and as an object holds them: whole minor units of the currency. */
object Amounts {
    /** How many digits the currency has after the point; two for a code this phone does not know. */
    fun digits(currency: String): Int = try {
        Currency.getInstance(currency).defaultFractionDigits.coerceAtLeast(0)
    } catch (_: IllegalArgumentException) {
        2
    }

    /** An amount in minor units as it is written: `12.50 EUR`. */
    fun format(amount: Long, currency: String): String = BigDecimal.valueOf(amount, digits(currency)).toPlainString() + " " + currency

    /** What was typed, in minor units: `12.5` and `12,50` are 1250 in a two-digit currency; null when it is no positive amount of it. */
    fun parse(text: String, currency: String): Long? = try {
        BigDecimal(text.trim().replace(',', '.')).movePointRight(digits(currency)).longValueExact().takeIf { it > 0 }
    } catch (_: NumberFormatException) {
        null
    } catch (_: ArithmeticException) {
        null
    }
}

/** A day as an expense or a settlement holds it: midnight UTC. */
internal fun dayMs(date: LocalDate): Long = date.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()

/** The day an expense or a settlement names. */
fun moneyDay(dateMs: Long): LocalDate = LocalDate.ofEpochDay(Math.floorDiv(dateMs, 86_400_000L))

/** What the expense form holds. Whether it adds up is the core's to say. */
data class ExpenseForm(
    val description: String,
    /** In minor units of the currency. */
    val amount: Long,
    val currency: String,
    val paidBy: Uuid,
    /** Who it is split among, each with a weight or an exact amount when the split needs one (0 otherwise). */
    val participants: List<Pair<Uuid, Long>>,
    val split: Split = Split.EQUAL,
    val kind: ExpenseKind = ExpenseKind.EXPENSE,
    val date: LocalDate,
)

/** A new pool of expenses, settled on its own. */
suspend fun AppModel.createPool(title: String) = write { g -> core.createObject(g, null, ObjectBody.ExpensePool(ExpensePool(title.trim(), false))) }

/** Archives a pool, or brings it back. */
suspend fun AppModel.archivePool(id: Uuid, archived: Boolean) = write { g ->
    val current = core.readObject(g, id)?.body as? ObjectBody.ExpensePool ?: return@write
    core.editObject(g, id, ObjectBody.ExpensePool(current.v1.copy(archived = archived)))
}

/** Opens a pool's expenses and settlements; null goes back to the pools. */
fun AppModel.openPool(id: Uuid?) = inGroup { it.copy(openPool = id) }

/** The general pool is created by the first phone that needs it, so every expense has a pool (06-object-types.md). */
private suspend fun AppModel.ensurePool(groupId: Uuid, pool: Uuid) {
    if (pool == core.generalPoolId(groupId) && core.readObject(groupId, pool) == null) {
        core.createObjectWithId(groupId, pool, null, ObjectBody.ExpensePool(ExpensePool(GENERAL_POOL_TITLE, false)))
    }
}

/** Saves the form as a new expense in [pool], or over [id]. */
suspend fun AppModel.saveExpense(pool: Uuid, id: Uuid?, form: ExpenseForm) = write { g ->
    val expense = ObjectBody.Expense(
        Expense(
            form.amount, form.currency.trim().uppercase(), form.paidBy, form.participants.map { Participant(it.first, it.second) },
            form.split, form.kind, form.description.trim(), dayMs(form.date),
        ),
    )
    if (id == null) {
        ensurePool(g, pool)
        core.createObject(g, pool, expense)
    } else {
        core.editObject(g, id, expense)
    }
}

/** Deletes an expense and, by the core's cascade, its ticket shares. */
suspend fun AppModel.deleteExpense(id: Uuid) = write { g -> core.deleteObject(g, id) }

/** Records a payment made outside the app. It is never edited: undoing it is deleting it. */
suspend fun AppModel.addSettlement(pool: Uuid, from: Uuid, to: Uuid, amount: Long, currency: String, date: LocalDate) = write { g ->
    ensurePool(g, pool)
    core.createObject(g, pool, ObjectBody.Settlement(Settlement(from, to, amount, currency.trim().uppercase(), dayMs(date))))
}

suspend fun AppModel.deleteSettlement(id: Uuid) = write { g -> core.deleteObject(g, id) }

/** The slot a ticket's file is uploaded into. */
const val SLOT_FILE = "file"

/** A ticket of a ticket expense, for a member or for a plus-one by name, with its file when there is one. */
suspend fun AppModel.addTicketShare(expense: Uuid, holder: Uuid?, holderName: String = "", file: ByteArray? = null) = write { g ->
    fun share(ref: FileRef?) = ObjectBody.TicketShare(TicketShare(holder, if (holder == null) holderName.trim() else "", ShareStatus.HELD, ref))
    val id = core.createObject(g, expense, share(null))
    if (file != null) {
        try {
            core.editObject(g, id, share(core.uploadFile(g, id, SLOT_FILE, file)))
        } catch (e: CoreException) {
            core.deleteObject(g, id)
            throw e
        }
    }
}

/** Puts the ticket's file on a share, or another in its place. */
suspend fun AppModel.attachTicketFile(share: Uuid, file: ByteArray) = write { g ->
    val current = core.readObject(g, share)?.body as? ObjectBody.TicketShare ?: return@write
    core.editObject(g, share, ObjectBody.TicketShare(current.v1.copy(file = core.uploadFile(g, share, SLOT_FILE, file))))
}

/** Where a ticket stands: held, offered to someone else, used at the gate. */
suspend fun AppModel.setShareStatus(share: Uuid, status: ShareStatus) = write { g ->
    val current = core.readObject(g, share)?.body as? ObjectBody.TicketShare ?: return@write
    core.editObject(g, share, ObjectBody.TicketShare(current.v1.copy(status = status)))
}

/**
 * Hands a ticket to another member: the holder changes, and with it the
 * expense's participants (06-object-types.md, `ticket_share`): the new
 * holder is one, and the old one no longer is unless they hold another
 * ticket of the same expense.
 */
suspend fun AppModel.transferShare(share: Uuid, to: Uuid) = write { g ->
    val held = core.readObject(g, share) ?: return@write
    val current = (held.body as? ObjectBody.TicketShare)?.v1 ?: return@write
    val from = current.holderUserId
    if (from == to) return@write
    core.editObject(g, share, ObjectBody.TicketShare(current.copy(holderUserId = to, holderName = "", status = ShareStatus.HELD)))
    val expenseId = held.parentId ?: return@write
    val expense = (core.readObject(g, expenseId)?.body as? ObjectBody.Expense)?.v1 ?: return@write
    val stillHolding = core.listObjects(g).any { it.parentId == expenseId && it.id != share && (it.body as? ObjectBody.TicketShare)?.v1?.holderUserId == from }
    var participants = expense.participants
    if (from != null && !stillHolding) participants = participants.filter { it.userId != from }
    if (participants.none { it.userId == to }) participants = participants + Participant(to, 0)
    if (participants != expense.participants) core.editObject(g, expenseId, ObjectBody.Expense(expense.copy(participants = participants)))
}

/** Fetches a ticket's file for the person to look at; the screen hands it to a viewer and calls [closeFile]. */
suspend fun AppModel.openTicketFile(share: Uuid) = act {
    val g = mutable.value.group?.id ?: return@act
    val file = (core.readObject(g, share)?.body as? ObjectBody.TicketShare)?.v1?.file ?: return@act
    val bytes = core.downloadFile(g, share, file)
    inGroup { it.copy(openFile = OpenFile(share, bytes)) }
}

fun AppModel.closeFile() = inGroup { it.copy(openFile = null) }
