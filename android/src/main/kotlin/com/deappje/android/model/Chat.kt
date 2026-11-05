package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/** The message a reply quotes, as the reply shows it. */
data class ReplyExcerpt(val id: Uuid, val authorName: String, val excerpt: String)

/** A chat message. */
data class MessageRow(
    val id: Uuid,
    val text: String,
    val author: Uuid,
    val authorName: String,
    /** Whether the reader wrote it: edit and delete are offered on one's own only. */
    val own: Boolean,
    val authoredAtMs: Long,
    val edited: Boolean,
    val pending: Boolean,
    /** What it answers, when it is a reply; the quoted message may be gone. */
    val replyTo: ReplyExcerpt?,
    val photos: List<PhotoRow>,
)

/** How much of a quoted message a reply shows. */
internal const val EXCERPT_CHARS = 80

internal fun excerpt(text: String): String {
    val line = text.trim().replace('\n', ' ')
    return if (line.length <= EXCERPT_CHARS) line else line.take(EXCERPT_CHARS - 1).trimEnd() + "…"
}

/** The group's messages, oldest first, replies in line with what they quote. */
internal fun chat(held: Held): List<MessageRow> = held.objects
    .mapNotNull { o ->
        (o.body as? ObjectBody.Message)?.let { message ->
            val quoted = message.v1.replyTo?.let { id ->
                val parent = held[id]
                val text = (parent?.body as? ObjectBody.Message)?.v1?.text
                ReplyExcerpt(id, parent?.let { held.name(it.author) }.orEmpty(), text?.let(::excerpt) ?: "A message that is gone")
            }
            MessageRow(
                o.id, message.v1.text, o.author, held.name(o.author), held.own(o), o.authoredAtMs, o.editedAtMs > o.authoredAtMs, o.pending,
                quoted, held.photos(o.id),
            )
        }
    }
    .sortedBy { it.authoredAtMs }
