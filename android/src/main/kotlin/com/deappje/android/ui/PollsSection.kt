package com.deappje.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.deappje.android.model.GroupState
import com.deappje.android.model.PollForm
import com.deappje.android.model.PollRow
import com.deappje.android.model.UiState
import com.deappje.android.model.createPoll
import com.deappje.android.model.deletePoll
import com.deappje.android.model.vote
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import uniffi.deappje_core.AnswerKind
import uniffi.deappje_core.PollKind

/**
 * Polls: a choice among options, or dates. Each shows the reader's own
 * answer and takes another, and what everyone answered together as the
 * core tallies it: the counts, who said what, which option leads.
 */
@Composable
fun PollsSection(state: UiState, group: GroupState, run: Run) {
    var creating by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        if (group.canWrite) TextButton(onClick = { creating = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("New poll") }
        if (group.polls.isEmpty()) Empty("No polls yet.")
        val list = rememberLazyListState()
        NewestInView(list, group.polls.map { it.id })
        LazyColumn(state = list) {
            items(group.polls, key = { it.id }) { poll -> PollCard(group, poll, run) }
        }
    }
    if (creating) PollDialog(state.busy, onDismiss = { creating = false }, onSave = { form -> run { createPoll(form) }; creating = false })
}

@Composable
private fun PollCard(group: GroupState, poll: PollRow, run: Run) {
    val open = group.canWrite && !poll.closed
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Column(Modifier.padding(16.dp)) {
            Text(poll.question, style = MaterialTheme.typography.titleMedium)
            Text(
                listOfNotNull(
                    byline(if (poll.own) "you" else poll.authorName, poll.authoredAtMs, false, poll.pending),
                    when {
                        poll.closed -> "closed"
                        poll.closesAtMs != null -> "closes ${time(poll.closesAtMs)}"
                        else -> null
                    },
                    if (poll.kind == PollKind.CHOICE && poll.multi) "several answers allowed" else null,
                ).joinToString(" · "),
                style = MaterialTheme.typography.bodySmall,
            )
            poll.options.forEach { option ->
                when (poll.kind) {
                    PollKind.CHOICE -> Row(
                        Modifier.fillMaxWidth().clickable(enabled = open) { run { vote(poll.id, option.id) } },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val chosen = option.mine == AnswerKind.YES
                        if (poll.multi) Checkbox(checked = chosen, onCheckedChange = { run { vote(poll.id, option.id) } }, enabled = open)
                        else RadioButton(selected = chosen, onClick = { run { vote(poll.id, option.id) } }, enabled = open)
                        Column(Modifier.weight(1f)) {
                            Text(option.text, fontWeight = if (option.leading) FontWeight.Bold else null)
                            if (option.yes > 0) Text(option.yesNames.joinToString(), style = MaterialTheme.typography.bodySmall)
                        }
                        // The count is the core's tally; the one in the lead is the one it names.
                        Text(if (option.leading) "${option.yes}, in the lead" else "${option.yes}", style = MaterialTheme.typography.bodyMedium)
                    }
                    PollKind.DATES -> Column(Modifier.padding(top = 8.dp)) {
                        Text(
                            listOfNotNull(option.slotMs?.let(::time) ?: option.text, if (option.leading) "in the lead" else null).joinToString(" · "),
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = if (option.leading) FontWeight.Bold else null,
                        )
                        Text(
                            listOfNotNull(
                                "yes ${option.yes}" + if (option.yesNames.isEmpty()) "" else " (${option.yesNames.joinToString()})",
                                "maybe ${option.maybe}" + if (option.maybeNames.isEmpty()) "" else " (${option.maybeNames.joinToString()})",
                                "no ${option.no}",
                            ).joinToString(" · "),
                            style = MaterialTheme.typography.bodySmall,
                        )
                        Row {
                            listOf(AnswerKind.YES to "Yes", AnswerKind.MAYBE to "Maybe", AnswerKind.NO to "No").forEach { (answer, title) ->
                                FilterChip(
                                    selected = option.mine == answer,
                                    onClick = { run { vote(poll.id, option.id, answer) } },
                                    enabled = open,
                                    label = { Text(title) },
                                    modifier = Modifier.padding(end = 6.dp),
                                )
                            }
                        }
                    }
                }
            }
            Text(
                listOfNotNull(
                    when (poll.voters) {
                        0 -> "Nobody has answered yet."
                        1 -> "One has answered."
                        else -> "${poll.voters} have answered."
                    },
                    if (!poll.voted && open) "You have not." else null,
                ).joinToString(" "),
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.padding(top = 4.dp),
            )
            if (poll.editable) TextButton(onClick = { run { deletePoll(poll.id) } }) { Text("Delete") }
        }
    }
}

/** The poll form: a question, and choices or dates. It says why it cannot be saved. */
@Composable
private fun PollDialog(busy: Boolean, onDismiss: () -> Unit, onSave: (PollForm) -> Unit) {
    val zone = ZoneId.systemDefault()
    var question by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf(PollKind.CHOICE) }
    var choices by remember { mutableStateOf(listOf("", "")) }
    var slots by remember {
        val first = LocalDateTime.now().truncatedTo(ChronoUnit.HOURS).plusDays(1)
        mutableStateOf(listOf(first, first.plusDays(1)))
    }
    var multi by remember { mutableStateOf(false) }
    val form = PollForm(question, kind, choices, slots.map { it.atZone(zone).toInstant().toEpochMilli() }, multi || kind == PollKind.DATES)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("New poll") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedTextField(value = question, onValueChange = { question = it }, label = { Text("Question") })
                Choice("Kind", listOf(PollKind.CHOICE to "A choice", PollKind.DATES to "Dates"), kind) { kind = it }
                when (kind) {
                    PollKind.CHOICE -> {
                        choices.forEachIndexed { index, text ->
                            OutlinedTextField(
                                value = text,
                                onValueChange = { changed -> choices = choices.toMutableList().also { it[index] = changed } },
                                label = { Text("Choice ${index + 1}") },
                                singleLine = true,
                            )
                        }
                        TextButton(onClick = { choices = choices + "" }) { Text("Another choice") }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Switch(checked = multi, onCheckedChange = { multi = it })
                            Text("Several answers allowed", modifier = Modifier.padding(start = 8.dp))
                        }
                    }
                    PollKind.DATES -> {
                        slots.forEachIndexed { index, slot ->
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                DayField("Day", slot.toLocalDate()) { day -> slots = slots.toMutableList().also { it[index] = day.atTime(slot.toLocalTime()) } }
                                TimeField("At", slot.toLocalTime()) { at -> slots = slots.toMutableList().also { it[index] = slot.toLocalDate().atTime(at) } }
                            }
                        }
                        TextButton(onClick = { slots = slots + slots.last().plusDays(1) }) { Text("Another date") }
                    }
                }
                form.problem?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
            }
        },
        confirmButton = { TextButton(onClick = { onSave(form) }, enabled = form.problem == null && !busy) { Text("Start") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
