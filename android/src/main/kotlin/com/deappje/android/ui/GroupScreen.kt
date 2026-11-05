package com.deappje.android.ui

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Scaffold
import androidx.compose.material3.PrimaryScrollableTabRow
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.deappje.android.model.Section
import com.deappje.android.model.UiState
import com.deappje.android.model.back
import com.deappje.android.model.dismissInvite
import com.deappje.android.model.invite
import com.deappje.android.model.showSection

/**
 * A group: its title, the sections as a scrolling bar under it in the one
 * order every shell has (docs/01-deappje/07-shells.md, "Screen map"), and
 * the open section's list.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupScreen(state: UiState, run: Run, snackbar: SnackbarHostState) {
    val group = state.group ?: return
    val context = LocalContext.current
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(group.name ?: "Group") },
                navigationIcon = { TextButton(onClick = { run { back() } }) { Text("Back") } },
                actions = { TextButton(onClick = { run { invite() } }, enabled = !state.busy) { Text("Invite") } },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            SyncIndicator(state)
            PrimaryScrollableTabRow(selectedTabIndex = group.section.ordinal, edgePadding = 8.dp) {
                Section.entries.forEach { section ->
                    Tab(
                        selected = section == group.section,
                        onClick = { run { showSection(section) } },
                        text = { Text(section.title) },
                    )
                }
            }
            // A photo opened anywhere (a post, a message, an album) is shown over the section it hangs in.
            val photo = group.photo
            if (photo != null) PhotoViewer(group, photo, run)
            else when (group.section) {
                Section.Timeline -> TimelineSection(state, group, run)
                Section.Chat -> ChatSection(state, group, run)
                Section.Photos -> PhotosSection(state, group, run)
                Section.Lists -> ListsSection(state, group, run)
                Section.Notes -> NotesSection(state, group, run)
                Section.Calendar -> CalendarSection(state, group, run)
                Section.Polls -> PollsSection(state, group, run)
                Section.Money -> MoneySection(state, group, run)
                Section.Places -> PlacesSection(state, group, run)
            }
        }
    }
    group.inviteLink?.let { link ->
        AlertDialog(
            onDismissRequest = { run { dismissInvite() } },
            title = { Text("Invite link") },
            text = { Text("$link\n\nShare it with the person; the part after # never reaches the server. Their device shows up under Approvals.") },
            confirmButton = {
                TextButton(onClick = {
                    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("deappje invite", link))
                    run { dismissInvite() }
                }) { Text("Copy") }
            },
            dismissButton = { TextButton(onClick = { run { dismissInvite() } }) { Text("Close") } },
        )
    }
}
