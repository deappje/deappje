package com.deappje.android.model

import uniffi.deappje_core.Answer
import uniffi.deappje_core.AnswerKind
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Poll
import uniffi.deappje_core.PollKind
import uniffi.deappje_core.PollOption
import uniffi.deappje_core.Uuid
import uniffi.deappje_core.Vote

/** One option of a poll as the core tallies it, with the reader's own answer on it. */
data class OptionRow(
    val id: Uuid,
    /** The text, for a choice. */
    val text: String,
    /** The slot, for a dates poll. */
    val slotMs: Long?,
    /** What the reader answered on it, if anything. */
    val mine: AnswerKind?,
    /** How many said yes, maybe and no; an option a voter left unanswered counts as their no. */
    val yes: Int = 0,
    val maybe: Int = 0,
    val no: Int = 0,
    /** Who said yes, and who said maybe, by name. */
    val yesNames: List<String> = emptyList(),
    val maybeNames: List<String> = emptyList(),
    /** Whether the core has it in the lead; several are on a tie, none before a vote. */
    val leading: Boolean = false,
)

/** A poll with its tally as the core derives it (`Core.pollTally`) and the reader's vote. */
data class PollRow(
    val id: Uuid,
    val question: String,
    val kind: PollKind,
    val multi: Boolean,
    val closesAtMs: Long?,
    val options: List<OptionRow>,
    /** Whether the reader has voted. */
    val voted: Boolean,
    /** Whether its closing time has passed by this phone's clock: no answer is offered any more. */
    val closed: Boolean,
    val author: Uuid,
    val authorName: String,
    val own: Boolean,
    val authoredAtMs: Long,
    val pending: Boolean,
    /** Whether its delete is offered: on one's own, and to a viewer never. */
    val editable: Boolean = own,
    /** How many members have voted. */
    val voters: Int = 0,
)

/** The group's polls, newest first, each as the core tallies it: its options in order, the counts, who leads. */
internal suspend fun AppModel.polls(groupId: Uuid, held: Held): List<PollRow> = held.objects
    .filter { it.body is ObjectBody.Poll }
    .sortedByDescending { it.authoredAtMs }
    .mapNotNull { o ->
        val poll = (o.body as ObjectBody.Poll).v1
        val tally = core.pollTally(groupId, o.id) ?: return@mapNotNull null
        val options = tally.options.map {
            OptionRow(
                it.optionId, it.text, it.slot, it.mine, it.yes.toInt(), it.maybe.toInt(), it.no.toInt(),
                it.yesVoters.map(held::name), it.maybeVoters.map(held::name), it.optionId in tally.leading,
            )
        }
        PollRow(
            o.id, poll.question, tally.kind, tally.multi, poll.closesAt, options, tally.voted, tally.closed,
            o.author, held.name(o.author), held.own(o), o.authoredAtMs, o.pending, held.editable(o), tally.voters.toInt(),
        )
    }

/** What the poll form holds: a question and either choices or dates. */
data class PollForm(
    val question: String,
    val kind: PollKind = PollKind.CHOICE,
    /** The choices' texts, for a choice poll. */
    val choices: List<String> = emptyList(),
    /** The slots, for a dates poll. */
    val slotsMs: List<Long> = emptyList(),
    /** Whether several answers may be yes. */
    val multi: Boolean = false,
    val closesAtMs: Long? = null,
) {
    /** Why this form is not saved, if it is not. */
    val problem: String?
        get() = when {
            question.isBlank() -> "The poll needs a question."
            kind == PollKind.CHOICE && choices.count { it.isNotBlank() } < 2 -> "A poll needs two choices or more."
            kind == PollKind.DATES && slotsMs.distinct().size < 2 -> "A date poll needs two dates or more."
            else -> null
        }
}

/** Starts a poll: the choices in the order given, the dates in theirs. */
suspend fun AppModel.createPoll(form: PollForm) = write { g ->
    form.problem?.let { throw Refusal(it) }
    val options = when (form.kind) {
        PollKind.CHOICE -> form.choices.filter { it.isNotBlank() }.mapIndexed { i, text -> PollOption(newId(), text.trim(), null, i + 1.0) }
        PollKind.DATES -> form.slotsMs.distinct().sorted().mapIndexed { i, slot -> PollOption(newId(), "", slot, i + 1.0) }
    }
    core.createObject(g, null, ObjectBody.Poll(Poll(form.question.trim(), form.kind, options, form.multi, form.closesAtMs)))
}

/** Deletes a poll and, by the core's cascade, its votes. */
suspend fun AppModel.deletePoll(id: Uuid) = write { g -> core.deleteObject(g, id) }

/**
 * The reader's answer on one option. A member has one vote a poll, so
 * voting again changes it and adds none: in a choice poll with one answer
 * the option becomes the choice; where several may be yes it is ticked or
 * unticked; in a dates poll the slot gets [answer] and the others keep
 * theirs.
 */
suspend fun AppModel.vote(poll: Uuid, option: Uuid, answer: AnswerKind = AnswerKind.YES) = write { g ->
    val me = mutable.value.userId
    val objects = core.listObjects(g)
    val asked = objects.firstOrNull { it.id == poll }?.body as? ObjectBody.Poll ?: return@write
    val mine = objects.firstOrNull { it.parentId == poll && it.author == me && it.body is ObjectBody.Vote }?.body as? ObjectBody.Vote
    val current = mine?.v1?.answers.orEmpty().associate { it.optionId to it.answer }
    val next = when {
        asked.v1.kind == PollKind.CHOICE && !asked.v1.multi -> mapOf(option to AnswerKind.YES)
        asked.v1.kind == PollKind.CHOICE -> if (current[option] == AnswerKind.YES) current - option else current + (option to AnswerKind.YES)
        else -> current + (option to answer)
    }
    // In the poll's own order, and only for options it still has.
    val answers = asked.v1.options.mapNotNull { o -> next[o.id]?.let { Answer(o.id, it) } }
    core.createObject(g, poll, ObjectBody.Vote(Vote(answers)))
}
