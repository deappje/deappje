package com.deappje.android.ui

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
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
import com.deappje.android.model.MemberPosition
import com.deappje.android.model.ShareFor
import com.deappje.android.model.SharingRow
import com.deappje.android.model.UiState
import com.deappje.android.model.ago
import com.deappje.android.model.shareLocation
import com.deappje.android.model.shareQuestion
import com.deappje.android.model.stopSharing
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

private val clockFormat = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)

/** When something ends, as a person reads it: the time of day today, and the day with it otherwise. */
fun clockTime(ms: Long, nowMs: Long = System.currentTimeMillis()): String {
    val zone = ZoneId.systemDefault()
    val at = Instant.ofEpochMilli(ms).atZone(zone)
    return if (at.toLocalDate() == Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()) clockFormat.format(at) else time(ms)
}

/** One share as the notice and the notification say it. */
fun sharingLine(row: SharingRow): String = "Sharing your position with ${row.groupName ?: "a group"} until ${clockTime(row.untilMs)}"

/** A member's position on the members page: who shares, how long ago it was taken and until when, never where. */
fun positionLine(position: MemberPosition, mine: Boolean): String =
    (if (mine) "You share your position" else "Shares their position") + " until ${clockTime(position.untilMs)} · taken ${ago(position.ageMs)}"

/**
 * The notice every screen shows while this phone shares its position: in
 * which group or groups and until when, each with its Stop.
 */
@Composable
fun SharingNotice(state: UiState, run: Run) {
    if (state.sharing.isEmpty()) return
    Surface(color = MaterialTheme.colorScheme.tertiaryContainer, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(start = 16.dp, end = 4.dp)) {
            for (row in state.sharing) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(sharingLine(row), style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                    TextButton(onClick = { run { stopSharing(row.groupId) } }) { Text("Stop") }
                }
            }
        }
    }
}

/**
 * Sharing one's position in the open group: how long, with what is shared
 * and with whom said first; then the phone's own question for its
 * location, and the model's answer to whatever the person allowed.
 */
@Composable
fun ShareDialog(groupName: String?, onDismiss: () -> Unit, run: Run) {
    var choice by remember { mutableStateOf(ShareFor.OneHour) }
    // Whatever the person allowed, the model asks the phone itself and says why when it may not share.
    fun share() {
        val chosen = choice
        run { shareLocation(chosen) }
        onDismiss()
    }
    // On Android 13 and later the service's notification, which says sharing is on, takes a leave of its own:
    // asked for once the location is allowed. Without it sharing goes on, and the notice on every screen says so.
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { share() }
    val location = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && granted.values.any { it }) {
            notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            share()
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Share your position?") },
        text = {
            Column {
                for (option in ShareFor.entries) {
                    Row(
                        Modifier.fillMaxWidth().selectable(selected = option == choice, onClick = { choice = option }),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(selected = option == choice, onClick = { choice = option })
                        Text("For ${option.title}")
                    }
                }
                Text(shareQuestion(groupName, choice), style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(top = 8.dp))
            }
        },
        confirmButton = { TextButton(onClick = { location.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)) }) { Text("Share") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
