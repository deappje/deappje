package com.deappje.android.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.ui.unit.dp
import com.deappje.android.media.rememberPhotoSources
import com.deappje.android.model.DEFAULT_RETENTION_MONTHS
import com.deappje.android.model.GroupState
import com.deappje.android.model.RETENTION_CHOICES
import com.deappje.android.model.UiState
import com.deappje.android.model.UploadQuality
import com.deappje.android.model.exportGroup
import com.deappje.android.model.saveGroupSettings
import com.deappje.android.model.setGroupPicture
import com.deappje.android.model.setGroupUploadQuality
import uniffi.deappje_core.GroupKind

private fun retention(months: Int): String = when (months) {
    0 -> "for good"
    1 -> "for a month"
    else -> "for $months months"
}

/**
 * The group's settings: its name, description, picture, how long chat
 * messages are kept and, for a subgroup, whether it is a group or a side
 * chat; and on this phone, the quality photos are uploaded at here.
 */
@Composable
fun SettingsPage(state: UiState, group: GroupState, run: Run) {
    val settings = group.settings
    var name by remember(settings?.name) { mutableStateOf(settings?.name.orEmpty()) }
    var description by remember(settings?.description) { mutableStateOf(settings?.description.orEmpty()) }
    var months by remember(settings?.retentionMonths) { mutableStateOf(settings?.retentionMonths ?: DEFAULT_RETENTION_MONTHS) }
    var kind by remember(settings?.kind) { mutableStateOf(settings?.kind ?: GroupKind.GROUP) }
    var subgroup by remember { mutableStateOf(false) }
    val sources = rememberPhotoSources { photos -> photos.firstOrNull()?.let { run { setGroupPicture(it.bytes) } } }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
        Text("Group settings", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(vertical = 8.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Thumb(settings?.avatar, 72.dp, description = "The group's picture")
            if (group.canWrite && settings != null) TextButton(onClick = sources.pick) { Text("Choose a picture") }
        }
        OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("Name") }, singleLine = true, enabled = group.canWrite, modifier = Modifier.fillMaxWidth())
        OutlinedTextField(value = description, onValueChange = { description = it }, label = { Text("Description") }, enabled = group.canWrite, modifier = Modifier.fillMaxWidth())
        Choice("Chat messages are kept", RETENTION_CHOICES.map { it to retention(it) }, months) { months = it }
        if (group.parentGroupId != null) {
            Choice("This subgroup is", listOf(GroupKind.GROUP to "a group of its own", GroupKind.CHAT to "a side chat"), kind) { kind = it }
        }
        if (group.canWrite) {
            Button(
                onClick = { val (n, d) = name to description; val (m, k) = months to kind; run { saveGroupSettings(n, d, m, k) } },
                enabled = name.isNotBlank() && !state.busy,
                modifier = Modifier.padding(vertical = 8.dp),
            ) { Text("Save") }
        }
        HorizontalDivider(Modifier.padding(vertical = 8.dp))
        Text("On this phone", style = MaterialTheme.typography.titleMedium)
        Choice(
            "Photos go up",
            listOf<Pair<UploadQuality?, String>>(null to "as this phone's default (${state.uploadQuality.title})") + UploadQuality.entries.map { it to it.title },
            group.uploadQuality,
        ) { quality -> run { setGroupUploadQuality(quality) } }
        Text("What you upload is what everyone gets: a photo is resized here, before it is encrypted.", style = MaterialTheme.typography.bodySmall)
        HorizontalDivider(Modifier.padding(vertical = 8.dp))
        TextButton(onClick = { run { exportGroup() } }, enabled = !state.busy) { Text("Export this group") }
        Text("Everything this phone holds of the group as one file you can read without the app: a page per section, the data, the small pictures. The full-size photos are not in it.", style = MaterialTheme.typography.bodySmall)
        if (group.canWrite) {
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            TextButton(onClick = { subgroup = true }) { Text("New subgroup") }
            Text("A subgroup is for some of this group's members, with a key of its own.", style = MaterialTheme.typography.bodySmall)
        }
    }
    if (subgroup) {
        var title by remember { mutableStateOf("") }
        var subKind by remember { mutableStateOf(GroupKind.GROUP) }
        AlertDialog(
            onDismissRequest = { subgroup = false },
            title = { Text("New subgroup") },
            text = {
                Column {
                    OutlinedTextField(value = title, onValueChange = { title = it }, label = { Text("Name") }, singleLine = true)
                    Choice("It is", listOf(GroupKind.GROUP to "a group of its own", GroupKind.CHAT to "a side chat"), subKind) { subKind = it }
                }
            },
            confirmButton = {
                TextButton(onClick = { val (t, k) = title to subKind; run { createGroup(t, group.id, k) }; subgroup = false }, enabled = title.isNotBlank()) { Text("Create") }
            },
            dismissButton = { TextButton(onClick = { subgroup = false }) { Text("Cancel") } },
        )
    }
}
