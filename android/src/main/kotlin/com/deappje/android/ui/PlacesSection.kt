package com.deappje.android.ui

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.deappje.android.model.CATEGORIES
import com.deappje.android.model.GroupState
import com.deappje.android.model.UiState
import com.deappje.android.model.VenueForm
import com.deappje.android.model.VenueRow
import com.deappje.android.model.deleteVenue
import com.deappje.android.model.form
import com.deappje.android.model.saveVenue
import com.deappje.android.model.title
import uniffi.deappje_core.Uuid

/**
 * The Map section, as far as it goes today: the group's recommendations,
 * the venues its members recommend, by category, each with what the others
 * say about it. The map itself and who shares their position come with
 * tiles of the project's own (docs/01-deappje/08-map.md); no shell embeds
 * a third party's map (docs/01-deappje/07-shells.md).
 */
@Composable
fun PlacesSection(state: UiState, group: GroupState, run: Run) {
    // The venue in the form: its id (null for a new one) and what the form starts with.
    var editing by remember { mutableStateOf<Pair<Uuid?, VenueForm>?>(null) }
    Column(Modifier.fillMaxSize()) {
        Text("Recommendations", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
        if (group.canWrite) TextButton(onClick = { editing = null to VenueForm("") }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Recommend a place") }
        if (group.places.isEmpty()) Empty("No recommendations yet.")
        LazyColumn {
            group.places.forEach { place ->
                item(key = place.category.name) {
                    Text(place.category.title(), style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(start = 16.dp, top = 12.dp, end = 16.dp))
                }
                items(place.venues.size, key = { place.venues[it].id }) { index ->
                    val venue = place.venues[index]
                    VenueCard(group, venue, run) { editing = venue.id to venue.form() }
                }
            }
        }
    }
    editing?.let { (id, initial) ->
        VenueDialog(id, initial, state.busy, onDismiss = { editing = null }, onSave = { form -> run { saveVenue(id, form) }; editing = null }, onDelete = { id?.let { run { deleteVenue(it) } }; editing = null })
    }
}

@Composable
private fun VenueCard(group: GroupState, venue: VenueRow, run: Run, onEdit: () -> Unit) {
    val context = LocalContext.current
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Column(Modifier.padding(16.dp)) {
            Text(venue.name, style = MaterialTheme.typography.titleMedium)
            if (venue.address.isNotBlank()) Text(venue.address, style = MaterialTheme.typography.bodyMedium)
            if (venue.notes.isNotBlank()) Text(venue.notes, style = MaterialTheme.typography.bodyMedium)
            venue.geo?.let { Text("At %.5f, %.5f".format(it.lat, it.lng), style = MaterialTheme.typography.bodySmall) }
            Text(listOfNotNull("recommended by ${venue.authorName}", if (venue.pending) "sending" else null).joinToString(" · "), style = MaterialTheme.typography.bodySmall)
            // A member wrote this link, so the card shows it as it is, and
            // only a web address opens: any other scheme (a dialler, another
            // app's own, a file) stays text a person can read and copy.
            val web = venue.opensAsWebsite
            if (venue.url.isNotBlank()) Text(venue.url, style = MaterialTheme.typography.bodySmall)
            Row {
                if (web) {
                    TextButton(onClick = {
                        try {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(venue.url)))
                        } catch (_: ActivityNotFoundException) {
                            run { notice("Nothing on this phone opens ${venue.url}") }
                        }
                    }) { Text("Website") }
                }
                if (group.canWrite) TextButton(onClick = onEdit) { Text("Edit") }
            }
            Reactions(venue.id, venue.reactions, group.canWrite, run)
            Comments(venue.id, venue.comments, group.canWrite, run)
        }
    }
}

/** The place form. */
@Composable
private fun VenueDialog(id: Uuid?, initial: VenueForm, busy: Boolean, onDismiss: () -> Unit, onSave: (VenueForm) -> Unit, onDelete: () -> Unit) {
    var form by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (id == null) "A place" else "Place") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedTextField(value = form.name, onValueChange = { form = form.copy(name = it) }, label = { Text("Name") }, singleLine = true)
                Choice("Kind", CATEGORIES.map { it to it.title() }, form.category) { form = form.copy(category = it) }
                OutlinedTextField(value = form.address, onValueChange = { form = form.copy(address = it) }, label = { Text("Address") })
                OutlinedTextField(value = form.url, onValueChange = { form = form.copy(url = it) }, label = { Text("Website") }, singleLine = true)
                OutlinedTextField(value = form.notes, onValueChange = { form = form.copy(notes = it) }, label = { Text("Why go there") })
                Row {
                    OutlinedTextField(value = form.latitude, onValueChange = { form = form.copy(latitude = it) }, label = { Text("Latitude") }, singleLine = true, modifier = Modifier.weight(1f))
                    OutlinedTextField(value = form.longitude, onValueChange = { form = form.copy(longitude = it) }, label = { Text("Longitude") }, singleLine = true, modifier = Modifier.weight(1f).padding(start = 8.dp))
                }
                Text("Where it is, if you know the numbers; picking it on a map comes with the map.", style = MaterialTheme.typography.bodySmall)
                form.problem?.takeIf { form.name.isNotBlank() }?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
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
