package com.deappje.android.ui

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.model.UiState
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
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

/**
 * Keeps a list whose newest row comes first at its top when a row arrives
 * while it is there. A lazy list holds on to the row it showed first, so
 * a new first row would land above the screen: a post just written would
 * not be seen. A list the person scrolled down in is left where it is.
 */
@Composable
fun NewestInView(list: LazyListState, keys: List<Any>) {
    var before by remember { mutableStateOf(keys.firstOrNull()) }
    val first = keys.firstOrNull()
    LaunchedEffect(first) {
        val was = before
        before = first
        if (was == null || first == was) return@LaunchedEffect
        val arrived = keys.indexOf(was)
        if (arrived > 0 && list.firstVisibleItemIndex == arrived && list.firstVisibleItemScrollOffset == 0) list.scrollToItem(0)
    }
}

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

private val dayFormat = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)

/** A day as this phone writes it. */
fun day(ms: Long): String = dayFormat.format(Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()))

/** One of a few, chosen from a menu. */
@Composable
fun <T> Choice(label: String, options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { open = true }) { Text("$label: ${options.firstOrNull { it.first == selected }?.second ?: ""}") }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (value, title) ->
                DropdownMenuItem(text = { Text(title) }, onClick = { onSelect(value); open = false })
            }
        }
    }
}

/** Something to do with one of a few, picked from a menu. */
@Composable
fun <T> Pick(label: String, options: List<Pair<T, String>>, onPick: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { open = true }, enabled = options.isNotEmpty()) { Text(label) }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (value, title) ->
                DropdownMenuItem(text = { Text(title) }, onClick = { onPick(value); open = false })
            }
        }
    }
}

private val dateFormat = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)

/** A calendar day as this phone writes it. */
fun dayText(date: LocalDate): String = dateFormat.format(date)
private val timeOfDayFormat = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)

/** A calendar day behind a button: the platform's date picker. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DayField(label: String, date: LocalDate?, onChange: (LocalDate) -> Unit) {
    var open by remember { mutableStateOf(false) }
    TextButton(onClick = { open = true }) { Text("$label: ${date?.let(dateFormat::format) ?: "no date"}") }
    if (open) {
        // The picker speaks in UTC midnights.
        val picker = rememberDatePickerState(initialSelectedDateMillis = date?.atStartOfDay(ZoneOffset.UTC)?.toInstant()?.toEpochMilli())
        DatePickerDialog(
            onDismissRequest = { open = false },
            confirmButton = {
                TextButton(onClick = {
                    picker.selectedDateMillis?.let { utc -> onChange(Instant.ofEpochMilli(utc).atZone(ZoneOffset.UTC).toLocalDate()) }
                    open = false
                }) { Text("OK") }
            },
            dismissButton = { TextButton(onClick = { open = false }) { Text("Cancel") } },
        ) { DatePicker(picker) }
    }
}

/** A time of day behind a button: the platform's time picker. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TimeField(label: String, time: LocalTime, onChange: (LocalTime) -> Unit) {
    var open by remember { mutableStateOf(false) }
    TextButton(onClick = { open = true }) { Text("$label: ${timeOfDayFormat.format(time)}") }
    if (open) {
        val picker = rememberTimePickerState(initialHour = time.hour, initialMinute = time.minute)
        AlertDialog(
            onDismissRequest = { open = false },
            text = { TimePicker(picker) },
            confirmButton = { TextButton(onClick = { onChange(LocalTime.of(picker.hour, picker.minute)); open = false }) { Text("OK") } },
            dismissButton = { TextButton(onClick = { open = false }) { Text("Cancel") } },
        )
    }
}
