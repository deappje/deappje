package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Post
import uniffi.deappje_core.ReactionCount
import uniffi.deappje_core.TimelineEntry
import uniffi.deappje_core.TimelineKind
import uniffi.deappje_core.Uuid

/**
 * One entry of the timeline as the core projects it (`Core.timeline`): a
 * post, or other activity folded into one line. What is folded, in which
 * order and how many is the core's; a row is its entry with the names and
 * the words the screen puts on it.
 */
sealed interface TimelineRow {
    /** Where it happened: the open group, or a subgroup of it this phone holds. */
    val groupId: Uuid

    /** When: the newest of what the entry folds. */
    val atMs: Long

    /** Unique in a timeline: what a list keys the row by. */
    val key: String
}

/** A post, with what hangs under it. */
data class PostRow(
    val id: Uuid,
    val text: String,
    val author: Uuid,
    val authorName: String,
    /** Whether the reader wrote it. */
    val own: Boolean,
    val authoredAtMs: Long,
    val edited: Boolean,
    /** Written here and not yet accepted by the server. */
    val pending: Boolean,
    val photos: List<PhotoRow>,
    val comments: List<CommentRow>,
    /** Its reactions per emoji as the core counts them, the most used first; `mine` where the reader is among them. */
    val reactions: List<ReactionCount>,
    /** Whether edit and delete are offered: on one's own, and to a viewer never. */
    val editable: Boolean = own,
    override val groupId: Uuid = "",
    /** The subgroup's name, when the post is a subgroup's showing in its parent's timeline. */
    val groupName: String? = null,
) : TimelineRow {
    override val atMs: Long get() = authoredAtMs
    override val key: String get() = "post/$id"
}

/** Where an activity entry leads: a section of its group and, there, what it is about. */
data class Lead(val groupId: Uuid, val section: Section, val open: Uuid? = null, val photo: Uuid? = null)

/** Activity that is no post, folded by the core into one line: "Anna added 12 photos to Summer". */
data class ActivityRow(
    val kind: TimelineKind,
    /** Who did it; nobody where the core cannot say (items ticked off). */
    val actor: Uuid?,
    val actorName: String?,
    override val atMs: Long,
    /** How many events the entry folds. */
    val count: Int,
    /** The objects of those events, newest first. */
    val objectIds: List<Uuid>,
    val subjectId: Uuid?,
    val subjectTitle: String,
    /** The line as the screen writes it. */
    val text: String,
    val lead: Lead,
    override val groupId: Uuid,
    /** The subgroup's name, when this happened in a subgroup. */
    val groupName: String? = null,
) : TimelineRow {
    override val key: String get() = "${kind.name}/${objectIds.firstOrNull()}/$atMs"
}

/** How many entries the timeline shows before more are asked for. */
const val TIMELINE_PAGE = 50

/**
 * The open group's timeline, as many entries as [limit]: the core's
 * projection, each entry dressed with what the phone holds of its objects.
 * A subgroup's entries come with their own group and are read from it.
 */
internal suspend fun AppModel.timeline(groupId: Uuid, held: Held, limit: Int): List<TimelineRow> {
    val entries = core.timeline(groupId, emptyList(), 0u, limit.toUInt())
    val groups = HashMap<Uuid, Held>().apply { put(groupId, held) }
    val names = mutable.value.groups.associate { it.view.id to it.name }
    val rows = ArrayList<TimelineRow>(entries.size)
    for (entry in entries) {
        val from = groups.getOrPut(entry.groupId) {
            // A subgroup's entry: its own rows, read by the same types; its members are the parent's, so are their names.
            val role = mutable.value.groups.firstOrNull { it.view.id == entry.groupId }?.view?.role.orEmpty()
            Held(core.listObjectsOf(entry.groupId, Section.Timeline.types, null), held.me, role != "viewer", held.people)
        }
        val groupName = if (entry.groupId == groupId) null else names[entry.groupId] ?: "a subgroup"
        (if (entry.kind == TimelineKind.POST) postRow(entry, from, groupName) else activityRow(entry, from, groupName))?.let(rows::add)
    }
    return rows
}

private fun postRow(entry: TimelineEntry, held: Held, groupName: String?): PostRow? {
    val post = entry.objectIds.firstOrNull()?.let { held[it] } ?: return null
    val text = (post.body as? ObjectBody.Post)?.v1?.text ?: return null
    val photos = held.photos(post.id).associateBy { it.id }
    val comments = held.comments(post.id).associateBy { it.id }
    return PostRow(
        post.id, text, post.author, held.name(post.author), held.own(post), post.authoredAtMs, entry.edited, post.pending,
        entry.photoIds.mapNotNull(photos::get), entry.commentIds.mapNotNull(comments::get), entry.reactions, held.editable(post),
        entry.groupId, groupName,
    )
}

private suspend fun AppModel.activityRow(entry: TimelineEntry, held: Held, groupName: String?): ActivityRow {
    val who = entry.actor?.let(held::name)
    val count = entry.count.toInt()
    // The newest object of the entry, for what it calls itself: one row read, whatever section it belongs to.
    val newest = entry.objectIds.firstOrNull()?.let { core.readObject(entry.groupId, it) }
    // What the newest object calls itself, for the kinds whose entry has no subject.
    val own = when (val body = newest?.body) {
        is ObjectBody.Album -> body.v1.title
        is ObjectBody.TodoList -> body.v1.title
        is ObjectBody.Note -> body.v1.title
        is ObjectBody.ExpensePool -> body.v1.title
        is ObjectBody.Event -> body.v1.title
        is ObjectBody.Poll -> body.v1.question
        is ObjectBody.Venue -> body.v1.name
        else -> ""
    }.ifBlank { "one without a name" }
    val subject = entry.subjectTitle.ifBlank { "something" }
    fun many(one: String, several: String) = if (count == 1) one else "$count $several"
    val did = when (entry.kind) {
        TimelineKind.POST -> "posted"
        TimelineKind.PHOTO_ADDED -> "added ${many("a photo", "photos")} to $subject"
        TimelineKind.ALBUM_CREATED -> if (count == 1) "made the album $own" else "made $count albums"
        TimelineKind.COMMENTED -> if (count == 1) "commented on $subject" else "commented $count times on $subject"
        TimelineKind.REACTED -> "reacted to $subject"
        TimelineKind.LIST_CREATED -> if (count == 1) "made the list $own" else "made $count lists"
        TimelineKind.TODO_ADDED -> "added ${many("an item", "items")} to $subject"
        TimelineKind.TODO_TICKED -> "${many("An item was", "items were")} ticked off on $subject"
        TimelineKind.NOTE_CREATED -> if (count == 1) "started the note $own" else "started $count notes"
        TimelineKind.NOTE_EDITED -> "wrote in $subject"
        TimelineKind.POOL_CREATED -> if (count == 1) "opened the pool $own" else "opened $count pools"
        TimelineKind.EXPENSE_ADDED -> {
            val expense = (newest?.body as? ObjectBody.Expense)?.v1
            if (count == 1 && expense != null) {
                "added ${Amounts.format(expense.amount, expense.currency)}" + expense.description.ifBlank { null }?.let { " for $it" }.orEmpty() + " to ${entry.subjectTitle.ifBlank { GENERAL_POOL_TITLE }}"
            } else {
                "added $count expenses to ${entry.subjectTitle.ifBlank { GENERAL_POOL_TITLE }}"
            }
        }
        TimelineKind.SETTLED -> "recorded ${many("a payment", "payments")} in ${entry.subjectTitle.ifBlank { GENERAL_POOL_TITLE }}"
        TimelineKind.EVENT_CREATED -> if (count == 1) "planned $own" else "planned $count events"
        TimelineKind.POLL_STARTED -> if (count == 1) "started the poll $own" else "started $count polls"
        TimelineKind.VOTED -> "voted on $subject"
        TimelineKind.MESSAGE_SENT -> "sent ${many("a message", "messages")}"
        TimelineKind.THREAD_REPLY -> "replied ${if (count == 1) "" else "$count times "}to $subject".replace("  ", " ")
        TimelineKind.VENUE_ADDED -> if (count == 1) "recommended $own" else "recommended $count places"
    }
    // Nobody is named where the core cannot say who (`todo_ticked`): the line stands by itself.
    val text = if (entry.actor == null) did else "${if (held.me == entry.actor) "You" else who} $did"
    val first = entry.objectIds.firstOrNull()
    val lead = when (entry.kind) {
        TimelineKind.POST -> Lead(entry.groupId, Section.Timeline)
        TimelineKind.PHOTO_ADDED -> Lead(entry.groupId, Section.Photos, entry.subjectId)
        TimelineKind.ALBUM_CREATED -> Lead(entry.groupId, Section.Photos, first)
        TimelineKind.COMMENTED, TimelineKind.REACTED -> when (entry.subjectType) {
            "Photo" -> Lead(entry.groupId, Section.Photos, photo = entry.subjectId)
            "Venue" -> Lead(entry.groupId, Section.Map)
            "Event" -> Lead(entry.groupId, Section.Calendar)
            "Poll" -> Lead(entry.groupId, Section.Polls)
            "Message" -> Lead(entry.groupId, Section.Chat)
            "Note" -> Lead(entry.groupId, Section.Notes, entry.subjectId)
            "TodoList" -> Lead(entry.groupId, Section.Lists, entry.subjectId)
            "Album" -> Lead(entry.groupId, Section.Photos, entry.subjectId)
            "Expense", "ExpensePool" -> Lead(entry.groupId, Section.Money)
            else -> Lead(entry.groupId, Section.Timeline)
        }
        TimelineKind.LIST_CREATED -> Lead(entry.groupId, Section.Lists, first)
        TimelineKind.TODO_ADDED, TimelineKind.TODO_TICKED -> Lead(entry.groupId, Section.Lists, entry.subjectId)
        TimelineKind.NOTE_CREATED -> Lead(entry.groupId, Section.Notes, first)
        TimelineKind.NOTE_EDITED -> Lead(entry.groupId, Section.Notes, entry.subjectId)
        TimelineKind.POOL_CREATED -> Lead(entry.groupId, Section.Money, first)
        TimelineKind.EXPENSE_ADDED, TimelineKind.SETTLED -> Lead(entry.groupId, Section.Money, entry.subjectId)
        TimelineKind.EVENT_CREATED -> Lead(entry.groupId, Section.Calendar, first)
        TimelineKind.POLL_STARTED -> Lead(entry.groupId, Section.Polls, first)
        TimelineKind.VOTED -> Lead(entry.groupId, Section.Polls, entry.subjectId)
        TimelineKind.MESSAGE_SENT, TimelineKind.THREAD_REPLY -> Lead(entry.groupId, Section.Chat)
        TimelineKind.VENUE_ADDED -> Lead(entry.groupId, Section.Map)
    }
    return ActivityRow(entry.kind, entry.actor, who, entry.atMs, count, entry.objectIds, entry.subjectId, entry.subjectTitle, text, lead, entry.groupId, groupName)
}

/** Goes to what an activity entry is about: its group when it is a subgroup's, the section, and there the album, the list, the note or the pool. */
suspend fun AppModel.follow(lead: Lead) {
    if (mutable.value.group?.id != lead.groupId) open(Screen.Group(lead.groupId))
    showSection(lead.section)
    when (lead.section) {
        Section.Photos -> {
            lead.open?.let(::openAlbum)
            lead.photo?.let { openPhoto(it) }
        }
        Section.Lists -> lead.open?.let(::openList)
        Section.Notes -> lead.open?.let { openNote(it) }
        Section.Money -> lead.open?.let(::openPool)
        Section.Calendar -> lead.open?.let { showEvent(it) }
        else -> {}
    }
}

/** Shows more of the timeline: the next page of the core's entries. */
suspend fun AppModel.showMoreTimeline() = quiet {
    inGroup { it.copy(timelineLimit = it.timelineLimit + TIMELINE_PAGE) }
    reloadGroup()
}

/** A post, with the photos picked for it. */
suspend fun AppModel.post(text: String, photos: List<ByteArray> = emptyList()) = write { g ->
    val id = core.createObject(g, null, ObjectBody.Post(Post(text.trim())))
    attach(g, id, photos)
}

suspend fun AppModel.editPost(id: Uuid, text: String) = write { g -> core.editObject(g, id, ObjectBody.Post(Post(text.trim()))) }

suspend fun AppModel.deletePost(id: Uuid) = write { g -> core.deleteObject(g, id) }
