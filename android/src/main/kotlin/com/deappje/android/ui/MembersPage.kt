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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.media.rememberPhotoSources
import com.deappje.android.model.DeviceRow
import com.deappje.android.model.GroupState
import com.deappje.android.model.MemberRow
import com.deappje.android.model.ROLES
import com.deappje.android.model.UiState
import com.deappje.android.model.addMember
import com.deappje.android.model.deleteGroup
import com.deappje.android.model.leaveGroup
import com.deappje.android.model.removeDevice
import com.deappje.android.model.removeMember
import com.deappje.android.model.saveProfile
import com.deappje.android.model.setProfilePicture
import com.deappje.android.model.setRole
import com.deappje.android.model.stopSharing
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
    var deleting by remember { mutableStateOf(false) }
    var removingDevice by remember { mutableStateOf<DeviceRow?>(null) }
    var sharing by remember { mutableStateOf(false) }
    // This phone's share here, if it shares: its end can be moved (sharing again) or it can be stopped.
    val shared = state.sharing.firstOrNull { it.groupId == group.id }
    Column(Modifier.fillMaxSize()) {
        Text("Members", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
        if (state.canShare && group.canWrite) {
            Row(Modifier.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                if (shared == null) {
                    TextButton(onClick = { sharing = true }) { Text("Share my position") }
                } else {
                    TextButton(onClick = { sharing = true }) { Text("Change until when") }
                    TextButton(onClick = { run { stopSharing(group.id) } }) { Text("Stop sharing") }
                }
            }
        }
        if (group.members.isEmpty()) Empty("The member list comes from the server; it is not here yet.")
        LazyColumn(Modifier.weight(1f)) {
            items(group.members, key = { it.userId }) { member ->
                ListItem(
                    leadingContent = { Thumb(member.avatar, 40.dp, description = "Picture of ${member.name}") },
                    headlineContent = { Text(if (member.me) "${member.name} (you)" else member.name) },
                    supportingContent = {
                        Column {
                            Text(listOfNotNull(member.role, if (member.joinedAtMs > 0) "joined ${day(member.joinedAtMs)}" else null, member.birthday?.let { "birthday ${birthday(it)}" }).joinToString(" · "))
                            // Until the map, a member's position is words: that they share, how long ago it was taken and until when.
                            member.position?.let { Text(positionLine(it, member.me), color = MaterialTheme.colorScheme.tertiary) }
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
            // The devices that hold the group's keys: every one of them can read what is written here.
            if (group.devices.isNotEmpty()) {
                item(key = "devices") { Text("Devices", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 16.dp, top = 16.dp, end = 16.dp)) }
            }
            items(group.devices, key = { "device/${it.deviceId}" }) { device ->
                ListItem(
                    headlineContent = { Text(if (device.thisDevice) "This device" else "${device.userName}'s ${device.platform} device") },
                    supportingContent = { Text(listOfNotNull("code ${device.fingerprint}", if (device.thisDevice) device.platform else null).joinToString(" · ")) },
                    trailingContent = if (device.removable) ({ TextButton(onClick = { removingDevice = device }) { Text("Remove") } }) else null,
                )
            }
        }
        Row(Modifier.padding(horizontal = 8.dp)) {
            // A subgroup takes its members from its parent.
            if (group.isAdmin && group.addable.isNotEmpty()) {
                Pick("Add a member", group.addable.map { it.userId to it.name }) { user -> run { addMember(user) } }
            }
            TextButton(onClick = { leaving = true }) { Text("Leave") }
            if (group.isAdmin) TextButton(onClick = { deleting = true }) { Text("Delete this group") }
        }
    }
    removingDevice?.let { device ->
        AlertDialog(
            onDismissRequest = { removingDevice = null },
            title = { Text("Remove this device?") },
            text = { Text("Your ${device.platform} device with the code ${device.fingerprint} gets no more keys, in any of your groups, and each of those groups gets a new key. What it already holds stays on it.") },
            confirmButton = { TextButton(onClick = { run { removeDevice(device.deviceId) }; removingDevice = null }) { Text("Remove") } },
            dismissButton = { TextButton(onClick = { removingDevice = null }) { Text("Cancel") } },
        )
    }
    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text("Delete ${group.name ?: "this group"} for everyone?") },
            text = { Text("The group and its subgroups go from the server and from this phone: every post, photo, list, note and file, for every member, and there is no way back. The other members' phones keep what they hold until each of them forgets it. Export it first if anyone wants a copy.") },
            confirmButton = { TextButton(onClick = { run { deleteGroup() }; deleting = false }) { Text("Delete for everyone") } },
            dismissButton = { TextButton(onClick = { deleting = false }) { Text("Cancel") } },
        )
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
    if (sharing) ShareDialog(group.name, { sharing = false }, run)
}

private fun birthday(b: Birthday): String {
    val month = Month.of(b.month.toInt().coerceIn(1, 12)).getDisplayName(TextStyle.FULL, Locale.getDefault())
    return listOfNotNull("${b.day} $month", b.year?.toString()).joinToString(" ")
}

/** One's own profile in this group: the name, the birthday, the picture. */
@Composable
private fun ProfileDialog(member: MemberRow, busy: Boolean, run: Run, onDismiss: () -> Unit) {
    // A name is the member's own once they wrote a profile; until then the row shows the start of their id.
    var name by remember { mutableStateOf(if (member.hasProfile) member.name else "") }
    var day by remember { mutableStateOf(member.birthday?.day?.toString().orEmpty()) }
    var month by remember { mutableStateOf(member.birthday?.month?.toInt()) }
    var year by remember { mutableStateOf(member.birthday?.year?.toString().orEmpty()) }
    val sources = rememberPhotoSources { photos -> photos.firstOrNull()?.let { run { setProfilePicture(it.bytes) } } }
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
                // A picture goes into the profile, so there has to be one.
                if (member.hasProfile) TextButton(onClick = sources.pick) { Text("Choose a picture") }
            }
        },
        confirmButton = { TextButton(onClick = { val (n, b) = name to born; run { saveProfile(n, b) }; onDismiss() }, enabled = name.isNotBlank() && !busy) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
