package com.deappje.android.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.deappje.android.model.CalendarRow
import com.deappje.android.model.EventEdit
import com.deappje.android.model.EventForm
import com.deappje.android.model.GroupState
import com.deappje.android.model.UiState
import com.deappje.android.model.closeEvent
import com.deappje.android.model.deleteEvent
import com.deappje.android.model.newEvent
import com.deappje.android.model.openEvent
import com.deappje.android.model.saveEvent
import com.deappje.android.model.setCalendarMirror
import com.deappje.android.model.showMonth
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.format.TextStyle
import java.util.Locale
import uniffi.deappje_core.Uuid

private val longDay = DateTimeFormatter.ofLocalizedDate(FormatStyle.FULL)
private val clock = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)

/**
 * The calendar as the core derives it, a month at a time: the group's
 * events, a yearly one in every year, and the members' birthdays, under
 * the day each starts on. Make an event, change one; and mirror the
 * group's calendar into this phone's own.
 */
@Composable
fun CalendarSection(state: UiState, group: GroupState, run: Run) {
    val context = LocalContext.current
    // The mirror writes the phone's calendar, which the person allows first.
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        if (granted.values.all { it }) run { setCalendarMirror(true) } else run { notice("Without the calendar permission there is nothing to mirror into.") }
    }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { run { showMonth(group.month.minusMonths(1)) } }) { Text("Earlier") }
            Text(
                "${group.month.month.getDisplayName(TextStyle.FULL_STANDALONE, Locale.getDefault())} ${group.month.year}",
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.weight(1f).padding(horizontal = 8.dp),
            )
            TextButton(onClick = { run { showMonth(group.month.plusMonths(1)) } }) { Text("Later") }
        }
        if (state.canMirror) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Mirror into this phone's calendar", modifier = Modifier.weight(1f))
                Switch(
                    checked = group.mirror,
                    onCheckedChange = { on ->
                        val allowed = CALENDAR_PERMISSIONS.all { ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED }
                        if (on && !allowed) permission.launch(CALENDAR_PERMISSIONS) else run { setCalendarMirror(on) }
                    },
                    enabled = !state.busy,
                )
            }
        }
        if (group.canWrite) TextButton(onClick = { run { newEvent() } }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("New event") }
        if (group.days.isEmpty()) Empty("Nothing in this month.")
        LazyColumn {
            group.days.forEach { day ->
                item(key = day.date.toString()) {
                    Text(longDay.format(day.date), style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(start = 16.dp, top = 12.dp, end = 16.dp))
                }
                items(day.entries.size, key = { day.entries[it].key }) { index ->
                    val entry = day.entries[index]
                    val line = line(entry)
                    ListItem(
                        headlineContent = { Text(if (entry.isEvent) entry.title else "${entry.title.ifBlank { "A member" }}'s birthday") },
                        supportingContent = if (line.isBlank()) null else ({ Text(line) }),
                        modifier = Modifier.clickable(enabled = group.canWrite && entry.isEvent) { run { openEvent(entry.objectId) } },
                    )
                }
            }
        }
    }
    group.editingEvent?.let { edit ->
        EventDialog(edit, state.busy, onDismiss = { run { closeEvent() } }, onSave = { form -> run { saveEvent(edit.id, form) } }, onDelete = { edit.id?.let { run { deleteEvent(it) } } })
    }
}

private val CALENDAR_PERMISSIONS = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)

/** What an entry's line says under its title: when, where, which year. */
private fun line(entry: CalendarRow): String {
    val zone = ZoneId.systemDefault()
    val whenText = when {
        !entry.isEvent -> entry.years?.takeIf { it > 0 }?.let { "turns $it" }
        entry.allDay && entry.lastDay == entry.firstDay -> "All day"
        entry.allDay -> "Until ${longDay.format(entry.lastDay)}"
        else -> {
            val start = Instant.ofEpochMilli(entry.startsMs).atZone(zone)
            val end = Instant.ofEpochMilli(entry.endsMs).atZone(zone)
            if (start.toLocalDate() == end.toLocalDate()) "${clock.format(start)} to ${clock.format(end)}" else "${clock.format(start)} until ${longDay.format(end.toLocalDate())}, ${clock.format(end)}"
        }
    }
    val which = if (entry.isEvent && entry.yearly) entry.years?.takeIf { it > 0 }?.let { "every year, the ${ordinal(it + 1)} time" } ?: "every year" else null
    return listOfNotNull(whenText, entry.location.ifBlank { null }, which, if (entry.pending) "sending" else null).joinToString(" · ")
}

private fun ordinal(n: Int): String = when {
    n % 100 in 11..13 -> "${n}th"
    n % 10 == 1 -> "${n}st"
    n % 10 == 2 -> "${n}nd"
    n % 10 == 3 -> "${n}rd"
    else -> "${n}th"
}

/** The event form. It says why it cannot be saved, and cannot be until it can. */
@Composable
private fun EventDialog(edit: EventEdit, busy: Boolean, onDismiss: () -> Unit, onSave: (EventForm) -> Unit, onDelete: () -> Unit) {
    var form by remember(edit) { mutableStateOf(edit.form) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (edit.id == null) "New event" else "Event") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedTextField(value = form.title, onValueChange = { form = form.copy(title = it) }, label = { Text("Title") }, singleLine = true)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Switch(checked = form.allDay, onCheckedChange = { form = form.copy(allDay = it) })
                    Text("All day", modifier = Modifier.padding(start = 8.dp))
                }
                DayField("Starts", form.start.toLocalDate()) { form = form.copy(start = it.atTime(form.start.toLocalTime())) }
                if (!form.allDay) TimeField("At", form.start.toLocalTime()) { form = form.copy(start = form.start.toLocalDate().atTime(it)) }
                DayField("Ends", form.end.toLocalDate()) { form = form.copy(end = it.atTime(form.end.toLocalTime())) }
                if (!form.allDay) TimeField("At", form.end.toLocalTime()) { form = form.copy(end = form.end.toLocalDate().atTime(it)) }
                OutlinedTextField(value = form.location, onValueChange = { form = form.copy(location = it) }, label = { Text("Where") }, singleLine = true)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Switch(checked = form.yearly, onCheckedChange = { form = form.copy(yearly = it) })
                    Text("Every year", modifier = Modifier.padding(start = 8.dp))
                }
                form.problem?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
            }
        },
        confirmButton = { TextButton(onClick = { onSave(form) }, enabled = form.problem == null && !busy) { Text("Save") } },
        dismissButton = {
            Row {
                if (edit.id != null) TextButton(onClick = onDelete) { Text("Delete") }
                TextButton(onClick = onDismiss) { Text("Cancel") }
            }
        },
    )
}
