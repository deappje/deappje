package com.deappje.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.model.GroupState
import com.deappje.android.model.NoteDetail
import com.deappje.android.model.UiState
import com.deappje.android.model.closeNote
import com.deappje.android.model.createNote
import com.deappje.android.model.deleteNote
import com.deappje.android.model.draftNote
import com.deappje.android.model.noteInEditor
import com.deappje.android.model.noteOffered
import com.deappje.android.model.openNote
import com.deappje.android.model.saveNote

/** Notes: the notes by title, and the editor. */
@Composable
fun NotesSection(state: UiState, group: GroupState, run: Run) {
    val note = group.note
    if (note != null) {
        NoteEditor(state, group, note, run)
        return
    }
    var creating by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        if (group.canWrite) TextButton(onClick = { creating = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("New note") }
        if (group.notes.isEmpty()) Empty("No notes yet.")
        LazyColumn {
            items(group.notes, key = { it.id }) { row ->
                ListItem(
                    headlineContent = { Text(row.title.ifBlank { "Untitled note" }) },
                    supportingContent = { Text(listOfNotNull("changed ${time(row.editedAtMs)}", if (row.pending) "sending" else null).joinToString(" · ")) },
                    modifier = Modifier.clickable { run { openNote(row.id) } },
                )
            }
        }
    }
    if (creating) {
        TextDialog("New note", "Title", "", onDismiss = { creating = false }, onSave = { title -> run { createNote(title) }; creating = false }, save = "Create", singleLine = true)
    }
}

/**
 * The editor. What is typed is told to the model as it is typed and saved
 * through the core's note session when the person says so, on leaving,
 * and around every sync; a save that comes back with another device's
 * writing merged in is taken when the editor still holds what was sent,
 * and left for the next save when the person typed on meanwhile.
 */
@Composable
private fun NoteEditor(state: UiState, group: GroupState, note: NoteDetail, run: Run) {
    val model = LocalModel.current
    var title by remember(note.id) { mutableStateOf(note.title) }
    var text by remember(note.id) { mutableStateOf(model.noteInEditor() ?: note.text) }
    // A save came back with someone else's writing merged in. If this editor still holds what that save was made
    // from, it takes the merged text; if the person typed on meanwhile, it keeps theirs and the next save merges.
    LaunchedEffect(note.id, note.revision) { model.noteOffered(note.id, note.revision, text)?.let { text = it } }
    var deleting by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
        Row {
            TextButton(onClick = { run { closeNote() } }) { Text("Notes") }
            if (group.canWrite) {
                TextButton(onClick = { val changed = title; run { saveNote(changed) } }, enabled = !state.busy) { Text("Save") }
                TextButton(onClick = { deleting = true }) { Text("Delete") }
            }
        }
        OutlinedTextField(value = title, onValueChange = { title = it }, label = { Text("Title") }, singleLine = true, enabled = group.canWrite, modifier = Modifier.fillMaxWidth())
        OutlinedTextField(
            value = text,
            onValueChange = {
                text = it
                model.draftNote(it)
            },
            label = { Text("Note") },
            enabled = group.canWrite,
            modifier = Modifier.fillMaxWidth().weight(1f).padding(vertical = 8.dp),
        )
    }
    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text("Delete this note?") },
            text = { Text("Everything written in it goes with it, on every device.") },
            confirmButton = { TextButton(onClick = { run { deleteNote(note.id) }; deleting = false }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { deleting = false }) { Text("Cancel") } },
        )
    }
}
