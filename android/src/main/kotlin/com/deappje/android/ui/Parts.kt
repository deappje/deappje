package com.deappje.android.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.model.UiState
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/**
 * The sync indicator: nothing while the last sync went through, the offline
 * state when the server could not be reached (what the phone holds stays on
 * the screen and writes wait in the outbox), or what the sync said failed.
 */
@Composable
fun SyncIndicator(state: UiState) {
    val text = when {
        state.offline -> "Offline. Showing what this phone holds; what you write goes out when the server is back."
        state.syncError != null -> "Sync: ${state.syncError}"
        else -> return
    }
    Surface(color = MaterialTheme.colorScheme.errorContainer, modifier = Modifier.fillMaxWidth()) {
        Text(text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
    }
}

private val timeFormat = DateTimeFormatter.ofLocalizedDateTime(FormatStyle.SHORT)

/** A moment as this phone writes it. */
fun time(ms: Long): String = timeFormat.format(Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()))

/** Who wrote something and when, as every list says it under an entry. */
fun byline(who: String, atMs: Long, edited: Boolean, pending: Boolean): String =
    listOfNotNull(who, time(atMs), if (edited) "edited" else null, if (pending) "sending" else null).joinToString(" · ")

/** What a list says when it has nothing to show. */
@Composable
fun Empty(text: String) {
    Text(text, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(16.dp))
}

/** One text to write or change, in a dialog. */
@Composable
fun TextDialog(title: String, label: String, initial: String, onDismiss: () -> Unit, onSave: (String) -> Unit, save: String = "Save", singleLine: Boolean = false) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { OutlinedTextField(value = text, onValueChange = { text = it }, label = { Text(label) }, singleLine = singleLine) },
        confirmButton = { TextButton(onClick = { onSave(text.trim()) }, enabled = text.isNotBlank()) { Text(save) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
