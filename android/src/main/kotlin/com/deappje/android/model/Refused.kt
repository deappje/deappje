package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.SyncReport
import uniffi.deappje_core.Uuid

/**
 * A write of this phone that the server refused for good at a sync
 * (`SyncReport.writesRefused`): it left the outbox and the object is as
 * the server has it again. The person is told, with the words that did
 * not go, so they are not lost with the write.
 */
data class RefusedRow(
    val key: String,
    val groupId: Uuid,
    /** The group's name as this phone knew it then. */
    val groupName: String?,
    /** `create`, `edit` or `delete`. */
    val write: String,
    /** What it was, in a word or two: a post, a list item. */
    val what: String,
    /** What the person had written: of a new object or an edit, when it has words. */
    val words: String?,
    /** Why, in the server's words. */
    val reason: String,
) {
    /** What happened, said to the person. */
    val told: String
        get() = when (write) {
            "create" -> "Not sent: your new $what."
            "edit" -> "Not saved: your change to the $what."
            else -> "Not deleted: the $what is back."
        }
}

private const val REFUSED = "refused/"

/** Between the fields of a kept row: a character nobody types. */
private const val FIELD = '\u001f'

/** The refused writes this phone still has to tell of: a sync names each once, so the shell keeps them until they are seen. */
internal fun AppModel.refusedWrites(): List<RefusedRow> = preferences.keys(REFUSED).mapNotNull { key ->
    val fields = preferences.get(key)?.split(FIELD) ?: return@mapNotNull null
    if (fields.size != 7) return@mapNotNull null
    RefusedRow(key, fields[0], fields[1].takeIf { it.isNotEmpty() }, fields[2], fields[3], fields[6].takeIf { fields[5] == "1" }, fields[4])
}

/** Takes note of what a sync says the server refused for good, and puts it before the person. */
internal suspend fun AppModel.noteRefused(report: SyncReport) {
    if (report.writesRefused.isEmpty()) return
    val names = mutable.value.groups.associate { it.view.id to it.name }
    val undeleted = report.writesRefused.filter { it.write == "delete" }.map { it.objectId }.toSet()
    for (refused in report.writesRefused) {
        // A delete has no body of its own: the object is back, and says what it is.
        val back = if (refused.write == "delete") core.readObject(refused.groupId, refused.objectId) else null
        // What went with a delete (the comments under a post) came back with it: the person deleted one thing, and is told of one.
        if (back?.parentId in undeleted) continue
        val body = refused.body ?: back?.body
        // A note's writing is bytes no shell reads: the core gives the note's text with it, as the person had it.
        val words = if (refused.write == "delete") null else (refused.text ?: body?.let(::words))?.takeIf { it.isNotBlank() }
        fun plain(text: String?) = text.orEmpty().replace(FIELD, ' ')
        preferences.set(
            REFUSED + refused.objectId + "/" + refused.write,
            listOf(refused.groupId, plain(names[refused.groupId]), refused.write, what(body), plain(refused.reason), if (words == null) "0" else "1", plain(words)).joinToString(FIELD.toString()),
        )
    }
    mutable.update { it.copy(refused = refusedWrites()) }
}

/** The person has seen what was refused. */
fun AppModel.dismissRefused() {
    for (key in preferences.keys(REFUSED)) preferences.set(key, null)
    mutable.update { it.copy(refused = emptyList()) }
}

/** What an object is, in a word or two, for telling a person about it. */
private fun what(body: ObjectBody?): String = when (body) {
    is ObjectBody.Post -> "post"
    is ObjectBody.Comment -> "comment"
    is ObjectBody.Message -> "message"
    is ObjectBody.Reaction -> "reaction"
    is ObjectBody.Photo -> "photo"
    is ObjectBody.Album -> "album"
    is ObjectBody.TodoList -> "list"
    is ObjectBody.TodoItem -> "list item"
    is ObjectBody.Note -> "note"
    is ObjectBody.NoteUpdate -> "writing in a note"
    is ObjectBody.Event -> "event"
    is ObjectBody.Poll -> "poll"
    is ObjectBody.Vote -> "vote"
    is ObjectBody.ExpensePool -> "pool"
    is ObjectBody.Expense -> "expense"
    is ObjectBody.Settlement -> "settlement"
    is ObjectBody.TicketShare -> "ticket"
    is ObjectBody.Venue -> "recommendation"
    is ObjectBody.MemberProfile -> "profile"
    is ObjectBody.GroupProfile -> "group settings"
    is ObjectBody.InviteSecret -> "invite"
    null -> "entry"
}

/** The words a person wrote into an object, where it has any. */
private fun words(body: ObjectBody): String? = when (body) {
    is ObjectBody.Post -> body.v1.text
    is ObjectBody.Comment -> body.v1.text
    is ObjectBody.Message -> body.v1.text
    is ObjectBody.Reaction -> body.v1.emoji
    is ObjectBody.Photo -> body.v1.caption
    is ObjectBody.Album -> body.v1.title
    is ObjectBody.TodoList -> body.v1.title
    is ObjectBody.TodoItem -> body.v1.text
    is ObjectBody.Note -> body.v1.title
    is ObjectBody.Event -> listOf(body.v1.title, body.v1.location).filter { it.isNotBlank() }.joinToString("\n")
    is ObjectBody.Poll -> (listOf(body.v1.question) + body.v1.options.map { it.text }).filter { it.isNotBlank() }.joinToString("\n")
    is ObjectBody.ExpensePool -> body.v1.title
    is ObjectBody.Expense -> body.v1.description
    is ObjectBody.Venue -> listOf(body.v1.name, body.v1.address, body.v1.url, body.v1.notes).filter { it.isNotBlank() }.joinToString("\n")
    is ObjectBody.MemberProfile -> body.v1.displayName
    is ObjectBody.GroupProfile -> listOf(body.v1.name, body.v1.description).filter { it.isNotBlank() }.joinToString("\n")
    else -> null
}
