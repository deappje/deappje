package com.deappje.android.model

import uniffi.deappje_core.AnswerKind
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.PollKind
import uniffi.deappje_core.Uuid

/** One option of a poll, with the reader's own answer on it. */
data class OptionRow(
    val id: Uuid,
    /** The text, for a choice. */
    val text: String,
    /** The slot, for a dates poll. */
    val slotMs: Long?,
    val pos: Double,
    /** What the reader answered on it, if anything. */
    val mine: AnswerKind?,
)

/** A poll with the reader's vote. The tally is the core's and comes with it. */
data class PollRow(
    val id: Uuid,
    val question: String,
    val kind: PollKind,
    val multi: Boolean,
    val closesAtMs: Long?,
    val options: List<OptionRow>,
    /** Whether the reader has voted. */
    val voted: Boolean,
    val author: Uuid,
    val authorName: String,
    val own: Boolean,
    val authoredAtMs: Long,
    val pending: Boolean,
)

/** The group's polls, newest first, options in `pos` order. */
internal fun polls(held: Held): List<PollRow> = held.objects
    .mapNotNull { o ->
        (o.body as? ObjectBody.Poll)?.v1?.let { poll ->
            val mine = held.under(o.id).firstOrNull { it.body is ObjectBody.Vote && held.own(it) }?.body as? ObjectBody.Vote
            val answers = mine?.v1?.answers.orEmpty().associate { it.optionId to it.answer }
            val options = poll.options
                .map { OptionRow(it.id, it.text, it.slot, it.pos, answers[it.id]) }
                .sortedWith(compareBy({ it.pos }, { it.id }))
            PollRow(o.id, poll.question, poll.kind, poll.multi, poll.closesAt, options, mine != null, o.author, held.name(o.author), held.own(o), o.authoredAtMs, o.pending)
        }
    }
    .sortedByDescending { it.authoredAtMs }
