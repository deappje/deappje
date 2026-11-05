package com.deappje.android.model

import uniffi.deappje_core.ExpenseKind
import uniffi.deappje_core.FileRef
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.ShareStatus
import uniffi.deappje_core.Split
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
