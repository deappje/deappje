package com.deappje.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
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
import androidx.compose.ui.unit.dp
import com.deappje.android.model.EventForm
import com.deappje.android.model.EventRow
import com.deappje.android.model.GroupState
import com.deappje.android.model.UiState
import com.deappje.android.model.deleteEvent
import com.deappje.android.model.eventForm
import com.deappje.android.model.newEventForm
import com.deappje.android.model.saveEvent
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import uniffi.deappje_core.Uuid

private val longDay = DateTimeFormatter.ofLocalizedDate(FormatStyle.FULL)
private val clock = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)

/**
 * The calendar: the group's events under the day they start on; make one,
 * change one. Member birthdays and the mirror into this phone's calendar
 * come with the core's calendar derivation.
 */
@Composable
fun CalendarSection(state: UiState, group: GroupState, run: Run) {
    val model = LocalModel.current
    // The event in the form: null for none, a pair of its id (null for a new one) and the form.
    var editing by remember { mutableStateOf<Pair<Uuid?, EventForm>?>(null) }
    Column(Modifier.fillMaxSize()) {
        if (group.canWrite) TextButton(onClick = { editing = null to model.newEventForm() }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("New event") }
        if (group.days.isEmpty()) Empty("Nothing planned yet.")
        LazyColumn {
            group.days.forEach { day ->
                item(key = day.date.toString()) {
                    Text(longDay.format(day.date), style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(start = 16.dp, top = 12.dp, end = 16.dp))
                }
                items(day.events.size, key = { day.events[it].id }) { index ->
                    val event = day.events[index]
                    ListItem(
                        headlineContent = { Text(event.title) },
                        supportingContent = { Text(listOfNotNull(whenText(model.eventForm(event)), event.location.ifBlank { null }, if (event.yearly) "every year" else null, if (event.pending) "sending" else null).joinToString(" · ")) },
                        modifier = Modifier.clickable(enabled = group.canWrite) { editing = event.id to model.eventForm(event) },
                    )
                }
            }
        }
    }
    editing?.let { (id, initial) ->
        EventDialog(id, initial, state.busy, onDismiss = { editing = null }, onSave = { form -> run { saveEvent(id, form) }; editing = null }, onDelete = { id?.let { run { deleteEvent(it) } }; editing = null })
    }
}

/** When an event is, as its line in the list says it. */
private fun whenText(form: EventForm): String = when {
    form.allDay && form.end.toLocalDate() == form.start.toLocalDate() -> "All day"
    form.allDay -> "Until ${longDay.format(form.end.toLocalDate())}"
    form.end.toLocalDate() == form.start.toLocalDate() -> "${clock.format(form.start)} to ${clock.format(form.end)}"
    else -> "${clock.format(form.start)} until ${longDay.format(form.end.toLocalDate())}, ${clock.format(form.end)}"
}

/** The event form. It says why it cannot be saved, and cannot be until it can. */
@Composable
private fun EventDialog(id: Uuid?, initial: EventForm, busy: Boolean, onDismiss: () -> Unit, onSave: (EventForm) -> Unit, onDelete: () -> Unit) {
    var form by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (id == null) "New event" else "Event") },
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
                if (id != null) TextButton(onClick = onDelete) { Text("Delete") }
                TextButton(onClick = onDismiss) { Text("Cancel") }
            }
        },
    )
}
