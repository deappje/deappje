package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Post
import uniffi.deappje_core.Uuid

/** A post as the timeline shows it. */
data class PostRow(
    val id: Uuid,
    val text: String,
    val author: Uuid,
    /** Whether the reader wrote it: edit and delete are offered on one's own only. */
    val own: Boolean,
    val authoredAtMs: Long,
    val edited: Boolean,
    /** Written here and not yet accepted by the server. */
    val pending: Boolean,
)

/** The group's posts, newest first. */
internal fun posts(held: Held): List<PostRow> = held.objects
    .mapNotNull { o ->
        (o.body as? ObjectBody.Post)?.let {
            PostRow(o.id, it.v1.text, o.author, held.own(o), o.authoredAtMs, o.editedAtMs > o.authoredAtMs, o.pending)
        }
    }
    .sortedByDescending { it.authoredAtMs }

suspend fun AppModel.post(text: String) = write { g -> core.createObject(g, null, ObjectBody.Post(Post(text.trim()))) }

suspend fun AppModel.editPost(id: Uuid, text: String) = write { g -> core.editObject(g, id, ObjectBody.Post(Post(text.trim()))) }

suspend fun AppModel.deletePost(id: Uuid) = write { g -> core.deleteObject(g, id) }
