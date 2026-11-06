package com.deappje.android.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.model.RefusedRow

/**
 * What the server refused for good at a sync, said once: what it was, the
 * words that did not go (they can be selected and copied), and why.
 */
@Composable
fun RefusedDialog(refused: List<RefusedRow>, onSeen: () -> Unit) {
    AlertDialog(
        onDismissRequest = onSeen,
        title = { Text(if (refused.size == 1) "One change did not go through" else "${refused.size} changes did not go through") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("The server refused them, so they are undone on this phone. What you wrote is below.", style = MaterialTheme.typography.bodyMedium)
                for (row in refused) {
                    Column(Modifier.fillMaxWidth().padding(top = 16.dp)) {
                        Text(row.told, style = MaterialTheme.typography.titleSmall)
                        row.words?.let { words ->
                            Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = MaterialTheme.shapes.small, modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                                SelectionContainer { Text(words, modifier = Modifier.padding(8.dp)) }
                            }
                        }
                        Text(
                            listOfNotNull(row.groupName?.let { "In $it." }, "The server said: ${row.reason}").joinToString(" "),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onSeen) { Text("OK") } },
    )
}
