package com.deappje.android.model

import uniffi.deappje_core.CoreException
import uniffi.deappje_core.Note
import uniffi.deappje_core.NoteSession
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/** A note in the list: its title; the body is read when it is opened. */
data class NoteRow(val id: Uuid, val title: String, val editedAtMs: Long, val pending: Boolean)

/** The group's notes by title. */
internal fun notes(held: Held): List<NoteRow> = held.objects
    .mapNotNull { o -> (o.body as? ObjectBody.Note)?.let { NoteRow(o.id, it.v1.title, o.editedAtMs, o.pending) } }
    .sortedBy { it.title.lowercase() }

/**
 * The note in the editor. [text] is the note as the core last answered
 * it. The editor shows its own text; when [revision] moves, a save came
 * back with someone else's writing merged in and the editor asks whether
 * that text is its to take ([noteOffered]).
 */
data class NoteDetail(val id: Uuid, val title: String, val text: String, val revision: Int = 0)

/** A save that came back with others' writing merged in, until the editor says whether it still holds what was sent. */
internal class NoteOffer(val noteId: Uuid, val revision: Int, val from: Uuid, val answered: NoteSession, val sent: String)

// The editor works in the core's note sessions (`Core.openNote`,
// `saveNoteSession`, `closeNoteSession`; core/AGENTS.md, and the notes
// rule every shell follows): a save writes the editor's text as an update
// against what its session stands on, never against what a sync brought
// since, and answers the merged note as a new session.
//  - The editor still holds what was sent: it shows the answered text and
//    goes on from the answered session; the old one is closed.
//  - The person typed on while the save ran: the old session is kept (it
//    now stands on what it saved), the answered one is closed, and the
//    next save sends the newer text.
// So nothing typed is ever replaced, and nothing another device wrote is
// ever overwritten. Which of the two it is, only the editor can say, on
// the thread the person types on: a merged text is an offer the editor
// answers (`noteOffered`), and until it has, the model goes on from
// neither session. A save is made when the person asks, when the editor
// is left, and around every sync, which is also how the editor comes to
// show what others wrote.

suspend fun AppModel.createNote(title: String) = write { g ->
    val id = core.createObject(g, null, ObjectBody.Note(Note(title.trim())))
    endNoteSessions()
    begin(g, id, title.trim())
}

/** Opens a note in the editor: its text as the phone holds it, and a session to save from. */
suspend fun AppModel.openNote(id: Uuid) = quiet {
    val g = mutable.value.group?.id ?: return@quiet
    flushNote()
    endNoteSessions()
    val title = (core.readObject(g, id)?.body as? ObjectBody.Note)?.v1?.title ?: return@quiet
    begin(g, id, title)
}

private suspend fun AppModel.begin(groupId: Uuid, noteId: Uuid, title: String) {
    val session = core.openNote(groupId, noteId)
    synchronized(noteLock) {
        noteSession = session.sessionId
        noteHeld = session.text
        noteOffer = null
    }
    inGroup { it.copy(note = NoteDetail(noteId, title, session.text)) }
}

/** What the editor holds now, told as it is typed; it reaches the store at the next save. */
fun AppModel.draftNote(text: String) = synchronized(noteLock) { if (noteSession != null) noteHeld = text }

/** The open note as the editor has it: what was typed, saved or not. An editor drawn again starts from this. */
fun AppModel.noteInEditor(): String? = synchronized(noteLock) { noteHeld } ?: mutable.value.group?.note?.text

/**
 * The editor asks, when the open note's [revision] moved, whether the
 * merged text is its to take: [holds] is what it shows right now. The
 * answer is the text to show instead when it still holds what the save
 * was made from, and null when the person typed on meanwhile (theirs
 * stays, and the next save merges) or when there is nothing to take.
 */
fun AppModel.noteOffered(noteId: Uuid, revision: Int, holds: String): String? = synchronized(noteLock) {
    val offer = noteOffer?.takeIf { it.noteId == noteId && it.revision == revision } ?: return@synchronized null
    settle(offer, taken = holds == offer.sent)
    if (holds == offer.sent) offer.answered.text else null
}

/** Must hold [AppModel.noteLock]. */
private fun AppModel.settle(offer: NoteOffer, taken: Boolean) {
    noteOffer = null
    if (taken) {
        staleSessions += offer.from
        noteSession = offer.answered.sessionId
        noteHeld = offer.answered.text
    } else {
        staleSessions += offer.answered.sessionId
    }
}

/** Saves the editor's text, and the title when it changed, and syncs. */
suspend fun AppModel.saveNote(title: String? = null) = write { g ->
    val note = mutable.value.group?.note ?: return@write
    val changed = title?.trim()?.takeIf { it != note.title }
    if (changed != null) core.editObject(g, note.id, ObjectBody.Note(Note(changed)))
}

/** Leaves the editor; what was written is saved first. */
suspend fun AppModel.closeNote() = act {
    refreshNow()
    endNoteSessions()
    inGroup { it.copy(note = null) }
}

/** Deletes a note and, by the core's cascade, everything written in it. */
suspend fun AppModel.deleteNote(id: Uuid) = write { g ->
    if (mutable.value.group?.note?.id == id) {
        endNoteSessions()
        inGroup { it.copy(note = null) }
    }
    core.deleteObject(g, id)
}

/** Closes every session the editor had: it is left. */
internal suspend fun AppModel.endNoteSessions() {
    val sessions = synchronized(noteLock) {
        val all = staleSessions + listOfNotNull(noteSession, noteOffer?.answered?.sessionId)
        staleSessions = emptyList()
        noteSession = null
        noteOffer = null
        noteHeld = null
        all
    }
    for (session in sessions.distinct()) closeQuietly(session)
}

private suspend fun AppModel.closeQuietly(session: Uuid) {
    try {
        core.closeNoteSession(session)
    } catch (_: CoreException) {
        // Already gone: the core keeps only the newest few.
    }
}

/**
 * One save of what the editor holds, by the rule above. Called before a
 * sync (what was typed goes out with it) and after it (what it brought
 * is merged into what the editor shows).
 */
internal suspend fun AppModel.flushNote() {
    val group = mutable.value.group ?: return
    val note = group.note ?: return
    val (session, sent, stale) = synchronized(noteLock) {
        // A merged text the editor has not answered for: if the person typed on, that answers it; if not,
        // the editor is about to, and nothing is saved from under it meanwhile (there is nothing new to save).
        noteOffer?.let { offer -> if (noteHeld != offer.sent) settle(offer, taken = false) }
        val closing = staleSessions
        staleSessions = emptyList()
        Triple(noteSession.takeIf { noteOffer == null }, noteHeld ?: note.text, closing)
    }
    stale.forEach { closeQuietly(it) }
    if (session == null) return
    val answered = try {
        // A viewer writes nothing: what others wrote reaches a viewer's editor through a session opened anew.
        if (group.canWrite) core.saveNoteSession(session, sent) else core.openNote(group.id, note.id)
    } catch (_: CoreException.Unknown) {
        // The note was deleted meanwhile: there is nothing to write into.
        endNoteSessions()
        inGroup { it.copy(note = null) }
        return
    } catch (_: CoreException.Forbidden) {
        // Made a viewer since the screen was drawn: nothing is saved, and the next reload shows the role.
        return
    } catch (_: CoreException.Invalid) {
        // The core no longer holds this session (it keeps the newest few): open the note again and go on from there.
        val again = core.openNote(group.id, note.id)
        synchronized(noteLock) { if (noteSession == session) noteSession = again.sessionId else staleSessions += again.sessionId }
        return
    }
    val revision = note.revision + 1
    val offered = synchronized(noteLock) {
        when {
            // The editor was left while the save ran: its sessions are closed with it.
            noteSession != session -> {
                staleSessions += answered.sessionId
                false
            }
            // The person typed on while the save ran: the old session stands, the answered one goes.
            noteHeld != sent -> {
                staleSessions += answered.sessionId
                false
            }
            // Nothing of anyone else's came in: go on from the answered session, and the editor need not know.
            answered.text == sent -> {
                staleSessions += session
                noteSession = answered.sessionId
                false
            }
            // Someone else's writing is merged in: the editor is asked; until it answers, the old session stands.
            else -> {
                noteOffer = NoteOffer(note.id, revision, session, answered, sent)
                true
            }
        }
    }
    inGroup { g ->
        val open = g.note?.takeIf { it.id == note.id } ?: return@inGroup g
        g.copy(note = if (offered) open.copy(text = answered.text, revision = revision) else if (answered.text == sent) open.copy(text = sent) else open)
    }
}

/** The open note's title as the store has it now; null when the note is gone. */
internal suspend fun AppModel.reloadNote(groupId: Uuid): NoteDetail? {
    val open = mutable.value.group?.takeIf { it.id == groupId }?.note ?: return null
    val title = (core.readObject(groupId, open.id)?.body as? ObjectBody.Note)?.v1?.title
    if (title == null) {
        endNoteSessions()
        return null
    }
    return open.copy(title = title)
}
