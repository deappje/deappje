package com.deappje.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.ListItem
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
import com.deappje.android.model.ActivityRow
import com.deappje.android.model.GroupState
import com.deappje.android.model.Picked
import com.deappje.android.model.PostRow
import com.deappje.android.model.UiState
import com.deappje.android.model.deletePost
import com.deappje.android.model.editPost
import com.deappje.android.model.follow
import com.deappje.android.model.openPhoto
import com.deappje.android.model.post
import com.deappje.android.model.showMoreTimeline
import uniffi.deappje_core.Uuid

/**
 * The timeline as the core projects it: the group's posts with their
 * photos, reactions and comments, and between them what happened in the
 * other sections, folded into a line each that leads to what it is about.
 * Write a post; edit or delete your own.
 */
@Composable
fun TimelineSection(state: UiState, group: GroupState, run: Run) {
    var draft by remember { mutableStateOf("") }
    var picked by remember { mutableStateOf(listOf<Picked>()) }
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
        if (group.timeline.isEmpty()) Empty("Nothing here yet.")
        val list = rememberLazyListState()
        NewestInView(list, group.timeline.map { it.key })
        LazyColumn(state = list) {
            items(group.timeline, key = { it.key }) { row ->
                when (row) {
                    is PostRow -> PostCard(group, row, run) { editing = row.id to row.text }
                    is ActivityRow -> ListItem(
                        headlineContent = { Text(row.text, style = MaterialTheme.typography.bodyMedium) },
                        supportingContent = { Text(listOfNotNull(time(row.atMs), row.groupName?.let { "in $it" }).joinToString(" · "), style = MaterialTheme.typography.bodySmall) },
                        modifier = Modifier.clickable { run { follow(row.lead) } },
                    )
                }
            }
            if (group.timelineHasMore) {
                item(key = "more") { TextButton(onClick = { run { showMoreTimeline() } }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Show earlier") } }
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

/** A post: its text, who and when, its photos, its reactions as the core counts them, its comments. */
@Composable
private fun PostCard(group: GroupState, post: PostRow, run: Run, onEdit: () -> Unit) {
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Column(Modifier.padding(16.dp)) {
            if (post.text.isNotEmpty()) Text(post.text, style = MaterialTheme.typography.bodyLarge)
            Text(
                listOfNotNull(byline(if (post.own) "you" else post.authorName, post.authoredAtMs, post.edited, post.pending), post.groupName?.let { "in $it" }).joinToString(" · "),
                style = MaterialTheme.typography.bodySmall,
            )
            if (post.editable) {
                Row {
                    TextButton(onClick = onEdit) { Text("Edit") }
                    TextButton(onClick = { run { deletePost(post.id) } }) { Text("Delete") }
                }
            }
            PhotoStrip(post.photos) { photo -> run { openPhoto(photo.id) } }
            ReactionCounts(post.id, post.reactions, group.canWrite, run)
            Comments(post.id, post.comments, group.canWrite, run)
        }
    }
}
