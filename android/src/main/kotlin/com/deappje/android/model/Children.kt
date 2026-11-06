package com.deappje.android.model

import uniffi.deappje_core.Comment
import uniffi.deappje_core.FileRef
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Photo
import uniffi.deappje_core.Reaction
import uniffi.deappje_core.Uuid

// What hangs under a post, a photo, a message or a venue: comments,
// reactions and photos are children of whatever they are about
// (docs/01-deappje/06-object-types.md).

/** A comment under something. */
data class CommentRow(
    val id: Uuid,
    val text: String,
    val author: Uuid,
    val authorName: String,
    /** Whether the reader wrote it. */
    val own: Boolean,
    val authoredAtMs: Long,
    val edited: Boolean,
    val pending: Boolean,
    /** Whether edit and delete are offered: on one's own, and to a viewer never. */
    val editable: Boolean = own,
)

/** One member's reaction on something; a member has at most one per target. */
data class ReactionRow(val id: Uuid, val emoji: String, val author: Uuid, val authorName: String, val own: Boolean)

/** A photo wherever it hangs: under a post, in an album, on a message. The thumbnail travels in the object. */
class PhotoRow(
    val id: Uuid,
    val parentId: Uuid?,
    val caption: String,
    val width: Int,
    val height: Int,
    val thumbnail: ByteArray,
    /** The full-size file, once it is uploaded. */
    val full: FileRef?,
    val author: Uuid,
    val authorName: String,
    val own: Boolean,
    val authoredAtMs: Long,
    val pending: Boolean,
    val comments: List<CommentRow>,
    val reactions: List<ReactionRow>,
    /** Whether the caption and the delete are offered: on one's own, and to a viewer never. */
    val editable: Boolean = own,
    /** When it was taken, if the file said. */
    val takenAtMs: Long? = null,
)

/** The comments under [parent], oldest first. */
internal fun Held.comments(parent: Uuid): List<CommentRow> = under(parent)
    .mapNotNull { o ->
        (o.body as? ObjectBody.Comment)?.let {
            CommentRow(o.id, it.v1.text, o.author, name(o.author), own(o), o.authoredAtMs, o.editedAtMs > o.authoredAtMs, o.pending, editable(o))
        }
    }
    .sortedBy { it.authoredAtMs }

/** The reactions on [parent], the reader's first. */
internal fun Held.reactions(parent: Uuid): List<ReactionRow> = under(parent)
    .mapNotNull { o -> (o.body as? ObjectBody.Reaction)?.let { o to ReactionRow(o.id, it.v1.emoji, o.author, name(o.author), own(o)) } }
    .sortedWith(compareBy({ !it.second.own }, { it.first.authoredAtMs }))
    .map { it.second }

/** The photos under [parent], in the order they were added. */
internal fun Held.photos(parent: Uuid): List<PhotoRow> = under(parent)
    .filter { it.body is ObjectBody.Photo }
    .sortedBy { it.authoredAtMs }
    .map { o ->
        val photo = (o.body as ObjectBody.Photo).v1
        PhotoRow(
            o.id, o.parentId, photo.caption, photo.width.toInt(), photo.height.toInt(), photo.thumbnail, photo.full,
            o.author, name(o.author), own(o), o.authoredAtMs, o.pending, comments(o.id), reactions(o.id), editable(o), photo.takenAt,
        )
    }

// ---- Writing them ----

/** A comment under [parent]: a post, a photo, a venue. */
suspend fun AppModel.comment(parent: Uuid, text: String) = write { g -> core.createObject(g, parent, ObjectBody.Comment(Comment(text.trim()))) }

/** Changes one's own comment; the core refuses another member's. */
suspend fun AppModel.editComment(id: Uuid, text: String) = write { g -> core.editObject(g, id, ObjectBody.Comment(Comment(text.trim()))) }

suspend fun AppModel.deleteComment(id: Uuid) = write { g -> core.deleteObject(g, id) }

/** The reader's reaction on [parent]; a second one replaces the first (one per member per target). */
suspend fun AppModel.react(parent: Uuid, emoji: String) = write { g -> core.createObject(g, parent, ObjectBody.Reaction(Reaction(emoji))) }

/** Takes the reader's reaction off [parent]. */
suspend fun AppModel.unreact(parent: Uuid) = write { g ->
    val me = mutable.value.userId
    core.listObjectsOf(g, listOf("Reaction"), parent).firstOrNull { it.author == me }?.let { core.deleteObject(g, it.id) }
}

/** The reactions a tap offers. */
val QUICK_REACTIONS: List<String> = listOf("👍", "❤️", "😂", "😮", "😢", "🎉")

/**
 * Attaches the [picked] images under [parent] (a post, an album, a
 * message): each is resized to the upload quality and gets its thumbnail
 * here, then the core seals the file and the photo names it. Nothing here
 * needs a network: the next sync uploads the file, and the photo after it.
 */
internal suspend fun AppModel.attach(groupId: Uuid, parent: Uuid, picked: List<Picked>) {
    if (picked.isEmpty()) return
    val codec = images ?: throw Refusal("This build has no image codec.")
    val quality = uploadQuality(groupId)
    for (image in picked) {
        val prepared = Media.prepare(codec, image.bytes, quality) ?: throw Refusal("That file is not an image this phone can read.")
        fun photo(full: FileRef?) = ObjectBody.Photo(
            Photo(prepared.size.width.toUInt(), prepared.size.height.toUInt(), prepared.takenAtMs, "", prepared.thumbnail, full),
        )
        val id = core.createObject(groupId, parent, photo(null))
        // Standard and high are JPEG whatever was picked; original is the file as it was, under its own name and kind.
        val reencoded = quality.maxEdge != null
        val name = fileName(image.name, "photo.jpg", if (reencoded) "jpg" else null)
        val kind = if (reencoded) "image/jpeg" else mediaType(image.mediaType)
        core.editObject(groupId, id, photo(attachTo(groupId, id, SLOT_FULL, prepared.full, name, kind)))
    }
}

/** The slot a photo's full-size file is uploaded into. */
const val SLOT_FULL = "full"

/** Adds photos under [parent]: an album, or a post or message that is already there. */
suspend fun AppModel.addPhotos(parent: Uuid, images: List<Picked>) = write { g -> attach(g, parent, images) }
