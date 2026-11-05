package com.deappje.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.deappje.android.model.AppModel
import com.deappje.android.model.Screen
import com.deappje.android.model.Stage
import com.deappje.android.model.back
import com.deappje.android.model.handedOver
import com.deappje.android.media.shareFile
import kotlinx.coroutines.Job

/** How a screen asks the model for something: launched in the app's scope, in order. */
typealias Run = (suspend AppModel.() -> Unit) -> Job

/** The model, for the few things a screen tells it as they happen (what is typed in the note editor). */
val LocalModel = staticCompositionLocalOf<AppModel> { error("no model in this composition") }

/** The screens, one at a time by the model's state; notices as snackbars. */
@Composable
fun DeappjeApp(model: AppModel, run: Run, onSignIn: () -> Unit) = CompositionLocalProvider(LocalModel provides model) {
    val state by model.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    // An export the model made goes to the share sheet, once.
    val context = LocalContext.current
    LaunchedEffect(state.outgoing) {
        val file = state.outgoing ?: return@LaunchedEffect
        shareFile(context, file.fileName, file.mimeType, file.bytes, "Export")
        model.handedOver()
    }
    LaunchedEffect(state.notice) {
        val notice = state.notice ?: return@LaunchedEffect
        snackbar.showSnackbar(notice)
        model.dismissNotice()
    }
    when (state.stage) {
        Stage.Restoring -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                CircularProgressIndicator()
                // Started without network: who is signed in is the server's to say, and the app asks again by itself.
                if (state.offline) Text("Offline. Waiting for the server to say who is signed in.", modifier = Modifier.padding(24.dp))
            }
        }
        Stage.SignIn -> SignInScreen(state, onSignIn, snackbar)
        Stage.SignedIn -> {
            val screen = state.screen
            BackHandler(enabled = screen != Screen.Groups) { run { back() } }
            when (screen) {
                Screen.Groups -> GroupsScreen(state, run, snackbar)
                Screen.Approvals -> ApprovalsScreen(state, run, snackbar)
                Screen.ThisDevice -> ThisDeviceScreen(state, run, snackbar)
                is Screen.Group -> GroupScreen(state, run, snackbar)
            }
        }
    }
}
