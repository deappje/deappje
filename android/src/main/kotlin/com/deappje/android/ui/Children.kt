package com.deappje.android.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AssistChip
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.deappje.android.media.PhotoSources
import com.deappje.android.model.CommentRow
import com.deappje.android.model.PhotoRow
import com.deappje.android.model.QUICK_REACTIONS
import com.deappje.android.model.ReactionRow
import com.deappje.android.model.comment
import com.deappje.android.model.deleteComment
import com.deappje.android.model.editComment
import com.deappje.android.model.react
import com.deappje.android.model.unreact
import uniffi.deappje_core.ReactionCount
import uniffi.deappje_core.Uuid

/** An image held as bytes (a thumbnail, an avatar, a downloaded photo), cropped to a square of [size]. */
@Composable
fun Thumb(bytes: ByteArray?, size: Dp, modifier: Modifier = Modifier, description: String? = null) {
    val bitmap = remember(bytes) { bytes?.takeIf { it.isNotEmpty() }?.let { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() } }
    val shape = RoundedCornerShape(8.dp)
    if (bitmap != null) {
        Image(bitmap, contentDescription = description, contentScale = ContentScale.Crop, modifier = modifier.size(size).clip(shape))
    } else {
        Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = shape, modifier = modifier.size(size)) { Box(Modifier.size(size)) }
    }
}

/** The photos hanging under something, as a row of thumbnails. */
@Composable
fun PhotoStrip(photos: List<PhotoRow>, onOpen: (PhotoRow) -> Unit) {
    if (photos.isEmpty()) return
    LazyRow(Modifier.padding(top = 8.dp)) {
        items(photos, key = { it.id }) { photo ->
            Thumb(photo.thumbnail, 96.dp, Modifier.padding(end = 6.dp).clickable { onOpen(photo) }, photo.caption.ifBlank { "Photo by ${photo.authorName}" })
        }
    }
}

/**
 * The reactions on something: each member's, the reader's own first (a tap
 * takes it off), and the ones a tap adds. A member has one reaction per
 * target, so choosing another replaces it.
 */
@Composable
fun Reactions(target: Uuid, reactions: List<ReactionRow>, canWrite: Boolean, run: Run) {
    val mine = reactions.firstOrNull { it.own }
    LazyRow(Modifier.padding(top = 4.dp)) {
        items(reactions, key = { it.id }) { reaction ->
            FilterChip(
                selected = reaction.own,
                onClick = { if (reaction.own && canWrite) run { unreact(target) } },
                label = { Text("${reaction.emoji} ${if (reaction.own) "you" else reaction.authorName}") },
                modifier = Modifier.padding(end = 6.dp),
            )
        }
        if (canWrite) {
            items(QUICK_REACTIONS.filter { it != mine?.emoji }) { emoji ->
                AssistChip(onClick = { run { react(target, emoji) } }, label = { Text(emoji) }, modifier = Modifier.padding(end = 6.dp))
            }
        }
    }
}

/**
 * A post's reactions as the core counts them: each emoji with how many
 * chose it, the reader's own marked (a tap takes it off, a tap on another
 * makes it the reader's), and the ones a tap adds.
 */
@Composable
fun ReactionCounts(target: Uuid, reactions: List<ReactionCount>, canWrite: Boolean, run: Run) {
    LazyRow(Modifier.padding(top = 4.dp)) {
        items(reactions, key = { it.emoji }) { reaction ->
            FilterChip(
                selected = reaction.mine,
                onClick = { if (canWrite) run { if (reaction.mine) unreact(target) else react(target, reaction.emoji) } },
                label = { Text("${reaction.emoji} ${reaction.count}") },
                modifier = Modifier.padding(end = 6.dp),
            )
        }
        if (canWrite) {
            items(QUICK_REACTIONS.filter { emoji -> reactions.none { it.emoji == emoji } }) { emoji ->
                AssistChip(onClick = { run { react(target, emoji) } }, label = { Text(emoji) }, modifier = Modifier.padding(end = 6.dp))
            }
        }
    }
}

/** The comments under something, oldest first; write one, edit or delete your own. */
@Composable
fun Comments(target: Uuid, comments: List<CommentRow>, canWrite: Boolean, run: Run) {
    var writing by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<CommentRow?>(null) }
    Column(Modifier.padding(top = 4.dp)) {
        comments.forEach { comment ->
            Column(Modifier.padding(vertical = 4.dp)) {
                Text(comment.text, style = MaterialTheme.typography.bodyMedium)
                Text(byline(if (comment.own) "you" else comment.authorName, comment.authoredAtMs, comment.edited, comment.pending), style = MaterialTheme.typography.bodySmall)
                if (comment.editable) {
                    Row {
                        TextButton(onClick = { editing = comment }) { Text("Edit") }
                        TextButton(onClick = { run { deleteComment(comment.id) } }) { Text("Delete") }
                    }
                }
            }
        }
        if (canWrite) TextButton(onClick = { writing = true }) { Text("Comment") }
    }
    if (writing) {
        TextDialog("Comment", "Your comment", "", onDismiss = { writing = false }, onSave = { text -> run { comment(target, text) }; writing = false }, save = "Send")
    }
    editing?.let { comment ->
        TextDialog("Edit comment", "Your comment", comment.text, onDismiss = { editing = null }, onSave = { text -> run { editComment(comment.id, text) }; editing = null })
    }
}

/** The ways to attach a photo, and how many wait to go with what is being written. */
@Composable
fun AttachRow(sources: PhotoSources, waiting: Int, onClear: () -> Unit) {
    Row(Modifier.padding(horizontal = 8.dp)) {
        TextButton(onClick = sources.pick) { Text("Add photos") }
        TextButton(onClick = sources.shoot) { Text("Camera") }
        if (waiting > 0) TextButton(onClick = onClear) { Text(if (waiting == 1) "1 photo, remove" else "$waiting photos, remove") }
    }
}
