package com.deappje.android.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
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
import androidx.compose.ui.unit.dp
import com.deappje.android.model.GroupPage
import com.deappje.android.model.GroupState
import com.deappje.android.model.Section
import com.deappje.android.model.UiState
import com.deappje.android.model.back
import com.deappje.android.model.showPage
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
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(group.name ?: "Group") },
                navigationIcon = { TextButton(onClick = { run { back() } }) { Text("Back") } },
                actions = {
                    Pick(
                        "More",
                        listOfNotNull(
                            GroupPage.Sections.takeIf { group.page != GroupPage.Sections }?.let { it to "Sections" },
                            GroupPage.Members to "Members",
                            (GroupPage.Invite to "Invite").takeIf { group.canInvite },
                            GroupPage.Settings to "Group settings",
                        ),
                    ) { page -> run { showPage(page) } }
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            SyncIndicator(state)
            SharingNotice(state, run)
            when (group.page) {
                GroupPage.Members -> MembersPage(state, group, run)
                GroupPage.Invite -> InvitePage(state, group, run)
                GroupPage.Settings -> SettingsPage(state, group, run)
                GroupPage.Sections -> Sections(state, group, run)
            }
        }
    }
}

/** The sections as a scrolling bar, and the open one's list; a photo opened anywhere is shown over the section it hangs in. */
@Composable
private fun Sections(state: UiState, group: GroupState, run: Run) {
    // A side chat has one section and needs no bar.
    if (group.sections.size > 1) {
        PrimaryScrollableTabRow(selectedTabIndex = group.sections.indexOf(group.section).coerceAtLeast(0), edgePadding = 8.dp) {
            group.sections.forEach { section ->
                Tab(
                    selected = section == group.section,
                    onClick = { run { showSection(section) } },
                    // What is new in a section since it was last shown, as the core counts it.
                    text = { Text(group.unread[section]?.let { "${section.title} ($it)" } ?: section.title) },
                )
            }
        }
    }
    val photo = group.photo
    if (photo != null) {
        PhotoViewer(group, photo, run)
        return
    }
    when (group.section) {
        Section.Timeline -> TimelineSection(state, group, run)
        Section.Chat -> ChatSection(state, group, run)
        Section.Photos -> PhotosSection(state, group, run)
        Section.Lists -> ListsSection(state, group, run)
        Section.Notes -> NotesSection(state, group, run)
        Section.Calendar -> CalendarSection(state, group, run)
        Section.Polls -> PollsSection(state, group, run)
        Section.Money -> MoneySection(state, group, run)
        Section.Map -> PlacesSection(state, group, run)
    }
}
