package com.deappje.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.deappje.android.model.AppModel
import com.deappje.android.model.Screen
import com.deappje.android.model.Stage
import kotlinx.coroutines.Job

/** How a screen asks the model for something: launched in the app's scope, in order. */
typealias Run = (suspend AppModel.() -> Unit) -> Job

/** The screens, one at a time by the model's state; notices as snackbars. */
@Composable
fun DeappjeApp(model: AppModel, run: Run, onSignIn: () -> Unit) {
    val state by model.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    LaunchedEffect(state.notice) {
        val notice = state.notice ?: return@LaunchedEffect
        snackbar.showSnackbar(notice)
        model.dismissNotice()
    }
    when (state.stage) {
        Stage.Restoring -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        Stage.SignIn -> SignInScreen(state, onSignIn, snackbar)
        Stage.SignedIn -> {
            val screen = state.screen
            BackHandler(enabled = screen != Screen.Groups) { run { open(Screen.Groups) } }
            when (screen) {
                Screen.Groups -> GroupsScreen(state, run, snackbar)
                Screen.Approvals -> ApprovalsScreen(state, run, snackbar)
                Screen.ThisDevice -> GroupsScreen(state, run, snackbar)
                is Screen.Group -> GroupScreen(state, run, snackbar)
            }
        }
    }
}
