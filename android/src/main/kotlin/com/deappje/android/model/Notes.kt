package com.deappje.android.model

import uniffi.deappje_core.CoreException
import uniffi.deappje_core.Note
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/** A note in the list: its title; the body is read when it is opened. */
data class NoteRow(val id: Uuid, val title: String, val editedAtMs: Long, val pending: Boolean)

/** The group's notes by title. */
internal fun notes(held: Held): List<NoteRow> = held.objects
    .mapNotNull { o -> (o.body as? ObjectBody.Note)?.let { NoteRow(o.id, it.v1.title, o.editedAtMs, o.pending) } }
    .sortedBy { it.title.lowercase() }

/**
 * The note in the editor. [text] is the note as the store has it; the
 * editor shows its own draft over it and takes [text] again whenever
 * [revision] moves, which is when another device's writing arrived.
 */
data class NoteDetail(val id: Uuid, val title: String, val text: String, val revision: Int = 0)

// The core saves a note as its whole text against the note as the store
// has it (`saveNote` is one editing session). So the editor's draft is
// handed over before every sync (AppModel.refreshNow), never after one: it
// is always saved against the text it was written on, and what another
// device wrote meanwhile is merged by the core, not overwritten here.

suspend fun AppModel.createNote(title: String) = write { g ->
    val id = core.createObject(g, null, ObjectBody.Note(Note(title.trim())))
    noteDraft = null
    noteKnown = ""
    inGroup { it.copy(note = NoteDetail(id, title.trim(), "")) }
}

/** Opens a note in the editor, read from the store. */
suspend fun AppModel.openNote(id: Uuid) = quiet {
    val g = mutable.value.group?.id ?: return@quiet
    flushNote()
    val title = (core.readObject(g, id)?.body as? ObjectBody.Note)?.v1?.title ?: return@quiet
    val text = core.readNote(g, id)
    noteDraft = null
    noteKnown = text
    inGroup { it.copy(note = NoteDetail(id, title, text)) }
}

/** What the editor holds now; it reaches the store at the next save or sync. */
fun AppModel.draftNote(text: String) {
    noteDraft = text
}

/** The open note as the editor last had it: what was typed, saved or not. An editor drawn again starts from this. */
fun AppModel.noteInEditor(): String? = noteDraft ?: mutable.value.group?.note?.text

/** Saves the editor's text, and the title when it changed, and syncs. */
suspend fun AppModel.saveNote(title: String? = null) = write { g ->
    val note = mutable.value.group?.note ?: return@write
    val changed = title?.trim()?.takeIf { it != note.title }
    if (changed != null) core.editObject(g, note.id, ObjectBody.Note(Note(changed)))
}

/** Leaves the editor; what was written is saved first. */
suspend fun AppModel.closeNote() = act {
    refreshNow()
    noteDraft = null
    noteKnown = null
    inGroup { it.copy(note = null) }
}

/** Deletes a note and, by the core's cascade, everything written in it. */
suspend fun AppModel.deleteNote(id: Uuid) = write { g ->
    if (mutable.value.group?.note?.id == id) {
        noteDraft = null
        noteKnown = null
        inGroup { it.copy(note = null) }
    }
    core.deleteObject(g, id)
}

/** Hands the editor's draft to the core, if it holds anything the store does not. */
internal suspend fun AppModel.flushNote() {
    val group = mutable.value.group ?: return
    val note = group.note ?: return
    val draft = noteDraft ?: return
    if (draft == noteKnown) return
    try {
        core.saveNote(group.id, note.id, draft)
        noteKnown = draft
    } catch (e: CoreException.Unknown) {
        // The note was deleted meanwhile: there is nothing to write into.
        noteDraft = null
    }
}

/** The open note as the store has it now; null when it is gone. */
internal suspend fun AppModel.reloadNote(groupId: Uuid): NoteDetail? {
    val open = mutable.value.group?.takeIf { it.id == groupId }?.note ?: return null
    val title = (core.readObject(groupId, open.id)?.body as? ObjectBody.Note)?.v1?.title
    if (title == null) {
        noteDraft = null
        noteKnown = null
        return null
    }
    val stored = core.readNote(groupId, open.id)
    if (stored == noteKnown) return open.copy(title = title, text = stored)
    // Not what this phone last wrote or read: another device's writing arrived.
    noteKnown = stored
    noteDraft = null
    return open.copy(title = title, text = stored, revision = open.revision + 1)
}
