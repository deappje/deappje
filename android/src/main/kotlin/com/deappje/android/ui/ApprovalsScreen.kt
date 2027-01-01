package com.deappje.android.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.deappje.android.media.QrScanner
import com.deappje.android.model.approvePairing
import com.deappje.android.model.Screen
import com.deappje.android.model.UiState

/**
 * The key requests this device may approve (docs/01-deappje/02-device.md):
 * the invite vouches for a joiner, the person compares the code the
 * requesting device shows, or scans the QR on its device page, which the
 * core checks against the key the request carries. There is no silent path.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ApprovalsScreen(state: UiState, run: Run, snackbar: SnackbarHostState) {
    val context = LocalContext.current
    var scanning by remember { mutableStateOf(false) }
    var pasted by remember { mutableStateOf("") }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) scanning = true else run { notice("Without the camera there is nothing to scan with. A code can be pasted instead.") }
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Approvals") },
                navigationIcon = { TextButton(onClick = { run { open(Screen.Groups) } }) { Text("Back") } },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        LazyColumn(Modifier.padding(padding)) {
            item(key = "notices") {
                Column {
                    SyncIndicator(state)
                    SharingNotice(state, run)
                }
            }
            item(key = "scan") {
                Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                    if (scanning) {
                        QrScanner(
                            onCode = { code ->
                                scanning = false
                                run { approvePairing(code) }
                            },
                            onFailure = { why ->
                                scanning = false
                                run { notice(why) }
                            },
                        )
                        Text("Hold the other device's This device page in view.", style = MaterialTheme.typography.bodySmall)
                        TextButton(onClick = { scanning = false }) { Text("Stop scanning") }
                    } else {
                        Button(
                            onClick = {
                                val allowed = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
                                if (allowed) scanning = true else permission.launch(Manifest.permission.CAMERA)
                            },
                            enabled = !state.busy,
                        ) { Text("Scan a device's code") }
                        Text(
                            "A device shows a square on its This device page. Scanning it approves that device for every group it asked for, after the core checked its key. The square carries a secret of that device: scan it off its screen, and pass its text along only where nobody else reads it.",
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.padding(top = 4.dp),
                        )
                        Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                            OutlinedTextField(value = pasted, onValueChange = { pasted = it }, label = { Text("Or paste its code") }, singleLine = true, modifier = Modifier.weight(1f))
                            TextButton(onClick = { val code = pasted; run { approvePairing(code) }; pasted = "" }, enabled = pasted.isNotBlank() && !state.busy) { Text("Approve") }
                        }
                    }
                }
            }
            if (state.pending.isEmpty()) {
                item(key = "none") { Text("No device is waiting.", modifier = Modifier.padding(16.dp)) }
            }
            items(state.pending, key = { it.request.requestId }) { row ->
                val request = row.request
                Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                    Column(Modifier.padding(16.dp)) {
                        Text(
                            if (row.own) "Your ${request.platform} device" else "${row.name ?: "A new member"}'s ${request.platform} device",
                            style = MaterialTheme.typography.titleMedium,
                        )
                        Text("Group: ${row.groupName ?: request.groupId}")
                        Text("Code: ${request.fingerprint}", style = MaterialTheme.typography.titleLarge)
                        Text(
                            when {
                                request.inviteVerified == true -> "Came through your invite link: the link vouches for it."
                                request.inviteVerified == false -> "Claims your invite link but the tag does not match. Do not approve."
                                request.needsPairing -> "No invite vouches for it: scan the square on its This device page, or paste its code, to approve it."
                                else -> "A device in the parent group: compare the code with the one on that device's screen before approving. Only a device that holds the parent's key can open what you approve."
                            },
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        Button(
                            onClick = { run { approve(request.requestId) } },
                            enabled = request.inviteVerified != false && !request.needsPairing && !state.busy,
                            modifier = Modifier.padding(top = 8.dp),
                        ) { Text("Approve") }
                    }
                }
            }
        }
    }
}
