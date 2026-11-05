package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/** A note in the list: its title; the body is read when it is opened. */
data class NoteRow(val id: Uuid, val title: String, val editedAtMs: Long, val pending: Boolean)

/** The group's notes by title. */
internal fun notes(held: Held): List<NoteRow> = held.objects
    .mapNotNull { o -> (o.body as? ObjectBody.Note)?.let { NoteRow(o.id, it.v1.title, o.editedAtMs, o.pending) } }
    .sortedBy { it.title.lowercase() }
