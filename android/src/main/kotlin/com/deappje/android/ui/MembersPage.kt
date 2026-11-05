package com.deappje.android.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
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
import androidx.compose.ui.unit.dp
import com.deappje.android.media.rememberPhotoSources
import com.deappje.android.model.GroupState
import com.deappje.android.model.MemberRow
import com.deappje.android.model.ROLES
import com.deappje.android.model.UiState
import com.deappje.android.model.leaveGroup
import com.deappje.android.model.removeMember
import com.deappje.android.model.saveProfile
import com.deappje.android.model.setProfilePicture
import com.deappje.android.model.setRole
import java.time.Month
import java.time.format.TextStyle
import java.util.Locale
import uniffi.deappje_core.Birthday

/**
 * The members with their roles. An admin changes a role and removes a
 * member, after which the group gets its next key; everyone edits their own
 * profile, and leaves.
 */
@Composable
fun MembersPage(state: UiState, group: GroupState, run: Run) {
    var removing by remember { mutableStateOf<MemberRow?>(null) }
    var profile by remember { mutableStateOf<MemberRow?>(null) }
    var leaving by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        Text("Members", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
        if (group.members.isEmpty()) Empty("The member list comes from the server; it is not here yet.")
        LazyColumn(Modifier.weight(1f)) {
            items(group.members, key = { it.userId }) { member ->
                ListItem(
                    leadingContent = { Thumb(member.avatar, 40.dp, description = "Picture of ${member.name}") },
                    headlineContent = { Text(if (member.me) "${member.name} (you)" else member.name) },
                    supportingContent = {
                        Column {
                            Text(listOfNotNull(member.role, "joined ${day(member.joinedAtMs)}", member.birthday?.let { "birthday ${birthday(it)}" }).joinToString(" · "))
                            Row {
                                if (member.me && group.canWrite) TextButton(onClick = { profile = member }) { Text("My profile") }
                                if (group.isAdmin) {
                                    Pick("Role", ROLES.filter { it != member.role }.map { it to it }) { role -> run { setRole(member.userId, role) } }
                                    if (!member.me) TextButton(onClick = { removing = member }) { Text("Remove") }
                                }
                            }
                        }
                    },
                )
            }
        }
        TextButton(onClick = { leaving = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Leave this group") }
    }
    removing?.let { member ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text("Remove ${member.name}?") },
            text = { Text("They keep what they already have on their devices. The group gets a new key, so nothing written from now on is theirs to read.") },
            confirmButton = { TextButton(onClick = { run { removeMember(member.userId) }; removing = null }) { Text("Remove") } },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("Cancel") } },
        )
    }
    if (leaving) {
        AlertDialog(
            onDismissRequest = { leaving = false },
            title = { Text("Leave ${group.name ?: "this group"}?") },
            text = { Text("This phone forgets the group and its keys. What you wrote stays with the group.") },
            confirmButton = { TextButton(onClick = { run { leaveGroup() }; leaving = false }) { Text("Leave") } },
            dismissButton = { TextButton(onClick = { leaving = false }) { Text("Cancel") } },
        )
    }
    profile?.let { member -> ProfileDialog(member, state.busy, run) { profile = null } }
}

private fun birthday(b: Birthday): String {
    val month = Month.of(b.month.toInt().coerceIn(1, 12)).getDisplayName(TextStyle.FULL, Locale.getDefault())
    return listOfNotNull("${b.day} $month", b.year?.toString()).joinToString(" ")
}

/** One's own profile in this group: the name, the birthday, the picture. */
@Composable
private fun ProfileDialog(member: MemberRow, busy: Boolean, run: Run, onDismiss: () -> Unit) {
    // A name is the member's own once they chose one; until then the row shows the start of their id.
    var name by remember { mutableStateOf(if (member.birthday != null || member.avatar != null || !member.userId.startsWith(member.name)) member.name else "") }
    var day by remember { mutableStateOf(member.birthday?.day?.toString().orEmpty()) }
    var month by remember { mutableStateOf(member.birthday?.month?.toInt()) }
    var year by remember { mutableStateOf(member.birthday?.year?.toString().orEmpty()) }
    val sources = rememberPhotoSources { photos -> photos.firstOrNull()?.let { run { setProfilePicture(it) } } }
    val born = day.trim().toUIntOrNull()?.let { d -> month?.let { m -> Birthday(m.toUInt(), d, year.trim().toUIntOrNull()) } }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("My profile here") },
        text = {
            Column {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("The name you go by") }, singleLine = true)
                Text("Birthday, if you like", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 8.dp))
                Row {
                    OutlinedTextField(value = day, onValueChange = { day = it.filter(Char::isDigit).take(2) }, label = { Text("Day") }, singleLine = true, modifier = Modifier.width(90.dp))
                    Choice("Month", listOf<Pair<Int?, String>>(null to "none") + Month.entries.map { it.value to it.getDisplayName(TextStyle.FULL, Locale.getDefault()) }, month) { month = it }
                }
                OutlinedTextField(value = year, onValueChange = { year = it.filter(Char::isDigit).take(4) }, label = { Text("Year, or leave empty") }, singleLine = true)
                if (member.avatar != null || name.isNotBlank()) TextButton(onClick = sources.pick) { Text("Choose a picture") }
            }
        },
        confirmButton = { TextButton(onClick = { val (n, b) = name to born; run { saveProfile(n, b) }; onDismiss() }, enabled = name.isNotBlank() && !busy) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
