package com.deappje.android.ui

import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.ListItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import com.deappje.android.model.GroupState
import com.deappje.android.model.UiState
import com.deappje.android.model.title

// The sections that so far only list what the group holds; each gets its
// own file as it grows.

@Composable
private fun Titles(rows: List<Triple<String, String, String?>>, empty: String) {
    if (rows.isEmpty()) Empty(empty)
    LazyColumn {
        items(rows, key = { it.first }) { (_, title, detail) ->
            ListItem(headlineContent = { Text(title) }, supportingContent = detail?.let { { Text(it) } })
        }
    }
}

@Composable
fun CalendarSection(state: UiState, group: GroupState, run: Run) =
    Titles(group.days.flatMap { day -> day.events.map { Triple(it.id, it.title, day.date.toString()) } }, "Nothing planned yet.")

@Composable
fun PollsSection(state: UiState, group: GroupState, run: Run) =
    Titles(group.polls.map { Triple(it.id, it.question, null) }, "No polls yet.")

@Composable
fun MoneySection(state: UiState, group: GroupState, run: Run) =
    Titles(group.pools.map { Triple(it.id, it.title, if (it.archived) "Archived" else null) }, "No pools yet.")

@Composable
fun PlacesSection(state: UiState, group: GroupState, run: Run) =
    Titles(group.places.flatMap { place -> place.venues.map { Triple(it.id, it.name, place.category.title()) } }, "No places yet.")
