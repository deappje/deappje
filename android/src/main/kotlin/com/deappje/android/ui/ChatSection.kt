package com.deappje.android.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.media.rememberPhotoSources
import com.deappje.android.model.GroupState
import com.deappje.android.model.MessageRow
import com.deappje.android.model.Picked
import com.deappje.android.model.Screen
import com.deappje.android.model.UiState
import com.deappje.android.model.deleteMessage
import com.deappje.android.model.editMessage
import com.deappje.android.model.openPhoto
import com.deappje.android.model.sendMessage

/**
 * The chat: messages oldest first, a reply with the start of what it
 * answers, photos, and edit and delete on one's own.
 */
@Composable
fun ChatSection(state: UiState, group: GroupState, run: Run) {
    var draft by remember { mutableStateOf("") }
    var picked by remember { mutableStateOf(listOf<Picked>()) }
    var replyingTo by remember { mutableStateOf<MessageRow?>(null) }
    var editing by remember { mutableStateOf<MessageRow?>(null) }
    var deleting by remember { mutableStateOf<MessageRow?>(null) }
    val sources = rememberPhotoSources { photos -> picked = picked + photos }
    val list = rememberLazyListState()
    // A new message brings the end of the chat into view.
    LaunchedEffect(group.chat.size) {
        if (group.chat.isNotEmpty()) list.scrollToItem(group.chat.size - 1)
    }
    Column(Modifier.fillMaxSize()) {
        // The subgroups that are side chats: each is a chat of its own, for some of this group's members.
        if (group.sideChats.isNotEmpty()) {
            LazyRow(Modifier.padding(horizontal = 12.dp)) {
                items(group.sideChats, key = { it.id }) { side ->
                    AssistChip(
                        onClick = { run { open(Screen.Group(side.id)) } },
                        enabled = !side.waiting,
                        label = { Text(side.name ?: "A side chat") },
                        modifier = Modifier.padding(end = 6.dp),
                    )
                }
            }
        }
        if (group.chat.isEmpty()) Empty("No messages yet.")
        LazyColumn(Modifier.weight(1f), state = list) {
            items(group.chat, key = { it.id }) { message ->
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
                    horizontalArrangement = if (message.own) Arrangement.End else Arrangement.Start,
                ) {
                    Card(Modifier.widthIn(max = 320.dp)) {
                        Column(Modifier.padding(12.dp)) {
                            message.replyTo?.let { quoted ->
                                Text(
                                    listOf(quoted.authorName, quoted.excerpt).filter { it.isNotEmpty() }.joinToString(": "),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(bottom = 4.dp),
                                )
                            }
                            if (message.text.isNotEmpty()) Text(message.text, style = MaterialTheme.typography.bodyLarge)
                            PhotoStrip(message.photos) { photo -> run { openPhoto(photo.id) } }
                            Text(
                                byline(if (message.own) "you" else message.authorName, message.authoredAtMs, message.edited, message.pending),
                                style = MaterialTheme.typography.bodySmall,
                            )
                            if (group.canWrite) {
                                Row {
                                    TextButton(onClick = { replyingTo = message }) { Text("Reply") }
                                    if (message.editable) {
                                        TextButton(onClick = { editing = message }) { Text("Edit") }
                                        TextButton(onClick = { if (message.hasReplies) deleting = message else run { deleteMessage(message.id) } }) { Text("Delete") }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if (group.canWrite) {
            replyingTo?.let { target ->
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        "Replying to ${if (target.own) "yourself" else target.authorName}: ${target.text.take(60)}",
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = { replyingTo = null }) { Text("Cancel") }
                }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(value = draft, onValueChange = { draft = it }, label = { Text("Write a message") }, modifier = Modifier.weight(1f))
                Spacer(Modifier.width(8.dp))
                Button(
                    onClick = {
                        val text = draft
                        val photos = picked
                        val target = replyingTo?.id
                        run { sendMessage(text, target, photos) }
                        draft = ""
                        picked = emptyList()
                        replyingTo = null
                    },
                    enabled = (draft.isNotBlank() || picked.isNotEmpty()) && !state.busy,
                ) { Text("Send") }
            }
            AttachRow(sources, picked.size) { picked = emptyList() }
        }
    }
    editing?.let { message ->
        TextDialog("Edit message", "Message", message.text, onDismiss = { editing = null }, onSave = { text -> run { editMessage(message.id, text) }; editing = null })
    }
    deleting?.let { message ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text("Delete this message?") },
            text = { Text("The replies in its thread go with it, on every device.") },
            confirmButton = { TextButton(onClick = { run { deleteMessage(message.id) }; deleting = null }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text("Cancel") } },
        )
    }
}
