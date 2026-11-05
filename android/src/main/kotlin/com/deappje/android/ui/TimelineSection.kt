package com.deappje.android.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.media.rememberPhotoSources
import com.deappje.android.model.GroupState
import com.deappje.android.model.UiState
import com.deappje.android.model.deletePost
import com.deappje.android.model.editPost
import com.deappje.android.model.openPhoto
import com.deappje.android.model.post
import uniffi.deappje_core.Uuid

/**
 * The timeline: write a post, read the group's newest first with their
 * photos, reactions and comments, edit or delete your own.
 */
@Composable
fun TimelineSection(state: UiState, group: GroupState, run: Run) {
    var draft by remember { mutableStateOf("") }
    var picked by remember { mutableStateOf(listOf<ByteArray>()) }
    var editing by remember { mutableStateOf<Pair<Uuid, String>?>(null) }
    val sources = rememberPhotoSources { photos -> picked = picked + photos }
    Column {
        if (group.canWrite) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = draft,
                    onValueChange = { draft = it },
                    label = { Text("Write a post") },
                    modifier = Modifier.weight(1f),
                )
                Spacer(Modifier.width(8.dp))
                Button(
                    onClick = {
                        val text = draft
                        val photos = picked
                        run { post(text, photos) }
                        draft = ""
                        picked = emptyList()
                    },
                    enabled = (draft.isNotBlank() || picked.isNotEmpty()) && !state.busy,
                ) { Text("Post") }
            }
            AttachRow(sources, picked.size) { picked = emptyList() }
        }
        if (group.timeline.isEmpty()) Empty("Nothing posted yet.")
        LazyColumn {
            items(group.timeline, key = { it.id }) { post ->
                Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
                    Column(Modifier.padding(16.dp)) {
                        Text(post.text, style = MaterialTheme.typography.bodyLarge)
                        Text(
                            byline(if (post.own) "you" else post.authorName, post.authoredAtMs, post.edited, post.pending),
                            style = MaterialTheme.typography.bodySmall,
                        )
                        if (post.editable) {
                            Row {
                                TextButton(onClick = { editing = post.id to post.text }) { Text("Edit") }
                                TextButton(onClick = { run { deletePost(post.id) } }) { Text("Delete") }
                            }
                        }
                        PhotoStrip(post.photos) { photo -> run { openPhoto(photo.id) } }
                        Reactions(post.id, post.reactions, group.canWrite, run)
                        Comments(post.id, post.comments, group.canWrite, run)
                    }
                }
            }
        }
    }
    editing?.let { (id, text) ->
        TextDialog(
            title = "Edit post",
            label = "Post",
            initial = text,
            onDismiss = { editing = null },
            onSave = { changed -> run { editPost(id, changed) }; editing = null },
        )
    }
}
