package com.deappje.android.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.deappje.android.model.Screen
import com.deappje.android.model.UiState
import com.deappje.android.model.UploadQuality
import com.deappje.android.model.exportAll
import com.deappje.android.model.setUploadQuality

/**
 * This device: the code a member compares before approving it and the QR
 * that says the core's pairing code for a member to scan, where its key
 * lives, the quality photos are uploaded at from here, and the way out.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ThisDeviceScreen(state: UiState, run: Run, snackbar: SnackbarHostState) {
    var deleting by remember { mutableStateOf(false) }
    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text("Delete your account?") },
            text = {
                Text(
                    "You leave every group you are in. A group you are alone in is deleted; one you are the only admin of gets its longest-standing member as admin. " +
                        "Your devices get no more keys, and this phone holds nothing afterwards: no group, no key, no session. What you wrote stays with the groups you leave. " +
                        "There is no way back. Export everything first if you want a copy.",
                )
            },
            confirmButton = { TextButton(onClick = { run { deleteAccount() }; deleting = false }) { Text("Delete my account") } },
            dismissButton = { TextButton(onClick = { deleting = false }) { Text("Cancel") } },
        )
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("This device") },
                navigationIcon = { TextButton(onClick = { run { open(Screen.Groups) } }) { Text("Back") } },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            SyncIndicator(state)
            SharingNotice(state, run)
            Text("This device's code", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 8.dp))
            SelectionContainer { Text(state.fingerprint, style = MaterialTheme.typography.displaySmall) }
            Text(
                "When this device asks for a group's keys without an invite link, a member compares this code with the one on their Approvals screen before approving, or scans the square below from there.",
                style = MaterialTheme.typography.bodySmall,
            )
            state.pairingQr?.let { QrImage(it, 220.dp, "This device's pairing code as a QR code") }
            HorizontalDivider(Modifier.padding(vertical = 12.dp))
            Text("Signed in as ${state.email ?: state.userId.orEmpty()}")
            Text("Device key: ${state.deviceKeyBackend}", style = MaterialTheme.typography.bodySmall)
            SelectionContainer { Text("Device id: ${state.deviceId}", style = MaterialTheme.typography.bodySmall) }
            Text("Environment: ${state.environment}", style = MaterialTheme.typography.bodySmall)
            HorizontalDivider(Modifier.padding(vertical = 12.dp))
            Choice("Photos go up", UploadQuality.entries.map { it to it.title }, state.uploadQuality) { quality -> run { setUploadQuality(quality) } }
            Text("This phone's default; a group's settings can say otherwise for that group. A photo is resized here, before it is encrypted.", style = MaterialTheme.typography.bodySmall)
            HorizontalDivider(Modifier.padding(vertical = 12.dp))
            TextButton(onClick = { run { exportAll() } }, enabled = !state.busy) { Text("Export everything") }
            Text("Every group this phone holds, in one file you can read without the app. The server keeps nothing for long: this is the backup.", style = MaterialTheme.typography.bodySmall)
            HorizontalDivider(Modifier.padding(vertical = 12.dp))
            Button(onClick = { run { logout() } }, enabled = !state.busy) { Text("Sign out") }
            Text("Signing out keeps this device's key and what it holds; signing in again goes on where it was.", style = MaterialTheme.typography.bodySmall)
            HorizontalDivider(Modifier.padding(vertical = 12.dp))
            TextButton(onClick = { deleting = true }, enabled = !state.busy) { Text("Delete my account") }
            Text("For good: you leave every group, and this phone and your other devices hold nothing afterwards.", style = MaterialTheme.typography.bodySmall)
        }
    }
}
