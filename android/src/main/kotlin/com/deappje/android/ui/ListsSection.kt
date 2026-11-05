package com.deappje.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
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
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.deappje.android.model.GroupState
import com.deappje.android.model.TodoItemRow
import com.deappje.android.model.TodoListRow
import com.deappje.android.model.UiState
import com.deappje.android.model.addItem
import com.deappje.android.model.createList
import com.deappje.android.model.dayMs
import com.deappje.android.model.dayOf
import com.deappje.android.model.deleteItem
import com.deappje.android.model.deleteList
import com.deappje.android.model.editItem
import com.deappje.android.model.moveItem
import com.deappje.android.model.openList
import com.deappje.android.model.renameList
import com.deappje.android.model.toggleItem
import uniffi.deappje_core.Uuid

/** Lists: the todo lists, and one list's items. */
@Composable
fun ListsSection(state: UiState, group: GroupState, run: Run) {
    val open = group.list
    if (open != null) {
        TodoItems(state, group, open, run)
        return
    }
    var creating by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        if (group.canWrite) TextButton(onClick = { creating = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("New list") }
        if (group.lists.isEmpty()) Empty("No lists yet.")
        LazyColumn {
            items(group.lists, key = { it.id }) { list ->
                ListItem(
                    headlineContent = { Text(list.title) },
                    supportingContent = { Text(list.items.filter { !it.done }.joinToString { it.text }.ifEmpty { if (list.items.isEmpty()) "Nothing on it yet" else "All done" }) },
                    modifier = Modifier.clickable { run { openList(list.id) } },
                )
            }
        }
    }
    if (creating) {
        TextDialog("New list", "Title", "", onDismiss = { creating = false }, onSave = { title -> run { createList(title) }; creating = false }, save = "Create", singleLine = true)
    }
}

/** One list: its items in order, each with its tick, who it is for and when; move one up or down. */
@Composable
private fun TodoItems(state: UiState, group: GroupState, list: TodoListRow, run: Run) {
    var draft by remember { mutableStateOf("") }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<TodoItemRow?>(null) }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(horizontal = 8.dp)) {
            TextButton(onClick = { run { openList(null) } }) { Text("Lists") }
            if (group.canWrite) {
                TextButton(onClick = { renaming = true }) { Text("Rename") }
                TextButton(onClick = { deleting = true }) { Text("Delete") }
            }
        }
        Text(list.title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 16.dp))
        if (list.items.isEmpty()) Empty("Nothing on this list yet.")
        LazyColumn(Modifier.weight(1f)) {
            itemsIndexed(list.items, key = { _, item -> item.id }) { index, item ->
                Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = item.done, onCheckedChange = { run { toggleItem(item.id) } }, enabled = group.canWrite)
                    Column(Modifier.weight(1f).clickable(enabled = group.canWrite) { editing = item }) {
                        Text(item.text, style = MaterialTheme.typography.bodyLarge, textDecoration = if (item.done) TextDecoration.LineThrough else null)
                        val detail = listOfNotNull(item.assigneeName?.let { "for $it" }, item.dueMs?.let { "by ${dayText(dayOf(it))}" }, if (item.pending) "sending" else null)
                        if (detail.isNotEmpty()) Text(detail.joinToString(" · "), style = MaterialTheme.typography.bodySmall)
                    }
                    if (group.canWrite) {
                        TextButton(onClick = { run { moveItem(item.id, index - 1) } }, enabled = index > 0) { Text("Up") }
                        TextButton(onClick = { run { moveItem(item.id, index + 1) } }, enabled = index < list.items.size - 1) { Text("Down") }
                    }
                }
            }
        }
        if (group.canWrite) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(value = draft, onValueChange = { draft = it }, label = { Text("Add an item") }, singleLine = true, modifier = Modifier.weight(1f))
                Spacer(Modifier.width(8.dp))
                Button(onClick = { val text = draft; run { addItem(list.id, text) }; draft = "" }, enabled = draft.isNotBlank() && !state.busy) { Text("Add") }
            }
        }
    }
    if (renaming) {
        TextDialog("Rename list", "Title", list.title, onDismiss = { renaming = false }, onSave = { title -> run { renameList(list.id, title) }; renaming = false }, singleLine = true)
    }
    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text("Delete this list?") },
            text = { Text("Its items go with it, on every device.") },
            confirmButton = { TextButton(onClick = { run { deleteList(list.id) }; deleting = false }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { deleting = false }) { Text("Cancel") } },
        )
    }
    editing?.let { item ->
        var text by remember(item.id) { mutableStateOf(item.text) }
        var assignee by remember(item.id) { mutableStateOf<Uuid?>(item.assignee) }
        var due by remember(item.id) { mutableStateOf(item.dueMs?.let(::dayOf)) }
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text("Item") },
            text = {
                Column {
                    OutlinedTextField(value = text, onValueChange = { text = it }, label = { Text("What") })
                    Choice("For", listOf<Pair<Uuid?, String>>(null to "Nobody in particular") + group.members.map { it.userId to if (it.me) "${it.name} (you)" else it.name }, assignee) { assignee = it }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        DayField("By", due) { due = it }
                        if (due != null) TextButton(onClick = { due = null }) { Text("No date") }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { val (t, a, d) = Triple(text, assignee, due?.let(::dayMs)); run { editItem(item.id, t, a, d) }; editing = null }, enabled = text.isNotBlank()) { Text("Save") }
            },
            dismissButton = {
                Row {
                    TextButton(onClick = { run { deleteItem(item.id) }; editing = null }) { Text("Delete") }
                    TextButton(onClick = { editing = null }) { Text("Cancel") }
                }
            },
        )
    }
}
