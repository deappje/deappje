package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Post
import uniffi.deappje_core.Uuid

/** A post as the timeline shows it, with what hangs under it. */
data class PostRow(
    val id: Uuid,
    val text: String,
    val author: Uuid,
    val authorName: String,
    /** Whether the reader wrote it: edit and delete are offered on one's own only. */
    val own: Boolean,
    val authoredAtMs: Long,
    val edited: Boolean,
    /** Written here and not yet accepted by the server. */
    val pending: Boolean,
    val photos: List<PhotoRow>,
    val comments: List<CommentRow>,
    val reactions: List<ReactionRow>,
    /** Whether edit and delete are offered: on one's own, and to a viewer never. */
    val editable: Boolean = own,
)

/**
 * The group's posts, newest first. The activity of the other sections,
 * collapsed and interleaved, is the core's timeline projection and comes
 * with it (docs/01-deappje/07-shells.md, "Order").
 */
internal fun timeline(held: Held): List<PostRow> = held.objects
    .mapNotNull { o ->
        (o.body as? ObjectBody.Post)?.let {
            PostRow(
                o.id, it.v1.text, o.author, held.name(o.author), held.own(o), o.authoredAtMs, o.editedAtMs > o.authoredAtMs, o.pending,
                held.photos(o.id), held.comments(o.id), held.reactions(o.id), held.editable(o),
            )
        }
    }
    .sortedByDescending { it.authoredAtMs }

/** A post, with the photos picked for it. */
suspend fun AppModel.post(text: String, photos: List<ByteArray> = emptyList()) = write { g ->
    val id = core.createObject(g, null, ObjectBody.Post(Post(text.trim())))
    attach(g, id, photos)
}

suspend fun AppModel.editPost(id: Uuid, text: String) = write { g -> core.editObject(g, id, ObjectBody.Post(Post(text.trim()))) }

suspend fun AppModel.deletePost(id: Uuid) = write { g -> core.deleteObject(g, id) }
