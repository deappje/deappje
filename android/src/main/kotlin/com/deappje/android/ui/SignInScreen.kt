package com.deappje.android.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.deappje.android.model.UiState

/** One button: Sign in with Basable, in the system browser. */
@Composable
fun SignInScreen(state: UiState, onSignIn: () -> Unit, onRetry: () -> Unit, snackbar: SnackbarHostState) {
    Scaffold(snackbarHost = { SnackbarHost(snackbar) }) { padding ->
        Column(
            modifier = Modifier.fillMaxSize().padding(padding).padding(24.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (state.signInUnreachable != null) {
                // The sign-in service out of reach is no failed sign-in: said as it is, with the step to try again.
                Text(
                    "The sign-in service cannot be reached. Nothing about your account changed; check the network and try again.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error,
                    textAlign = TextAlign.Center,
                )
                TextButton(onClick = onRetry, enabled = !state.busy) { Text("Try again") }
                Spacer(Modifier.height(16.dp))
            } else if (state.offline) {
                // A session the server never answered for cannot be known without it: said here, and asked again by itself.
                Text("The server cannot be reached.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
            }
            Text("deappje", style = MaterialTheme.typography.displaySmall)
            Spacer(Modifier.height(8.dp))
            Text("Your family's groups, end to end encrypted.", style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center)
            Spacer(Modifier.height(32.dp))
            Button(onClick = onSignIn, enabled = !state.busy) { Text("Sign in with Basable") }
            Spacer(Modifier.height(48.dp))
            Text(
                "Environment: ${state.environment}\nDevice key: ${state.deviceKeyBackend}\nThis device's code: ${state.fingerprint}",
                style = MaterialTheme.typography.bodySmall,
                textAlign = TextAlign.Center,
            )
        }
    }
}
