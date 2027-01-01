package com.deappje.android.ui

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.browser.customtabs.CustomTabsIntent
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.deappje.android.AppGraph
import com.deappje.android.DeappjeApplication
import com.deappje.android.Environment
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The one activity. It owns what only the platform does: the Custom Tab the
 * sign-in opens, the deappje://auth return that carries the code, an invite
 * link the phone was asked to open, and the foreground: a sync when the app comes forward and every 30 seconds while
 * it stays there (core/AGENTS.md, "Wake-ups"), with the approvals list
 * re-read each time since no sync lists it.
 */
class MainActivity : ComponentActivity() {
    private val graph: AppGraph get() = (application as DeappjeApplication).graph

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The app draws behind the system bars (Android 15 has it so anyway); this also makes their icons dark on the light theme.
        enableEdgeToEdge()
        returned(intent)
        setContent {
            DeappjeTheme {
                DeappjeApp(graph.model, graph::run, onSignIn = ::signIn, onRetrySignIn = ::retrySignIn)
            }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                while (true) {
                    graph.run { refresh() }
                    delay(SYNC_INTERVAL_MS)
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        graph.model.shown(true)
    }

    override fun onStop() {
        graph.model.shown(false)
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        returned(intent)
    }

    /** What the activity was opened with: the browser's way back, deappje://auth?code=..., or an invite link. */
    private fun returned(intent: Intent?) {
        val data = intent?.data ?: return
        when {
            data.scheme == "deappje" && data.host == "auth" -> data.getQueryParameter("code")?.let { code -> graph.run { finishLogin(code) } }
            // https://<environment>/join/<code>#<secret> (AndroidManifest.xml): the core reads the link whole.
            // Only this build's own host: the manifest's filter names it for links the system opens, but
            // the activity is exported, so another app can hand it an intent with any address in it.
            data.scheme == "https" && data.host.equals(Uri.parse(Environment.BASE_URL).host, ignoreCase = true) &&
                data.path.orEmpty().startsWith("/join/") -> graph.run { openLink(data.toString()) }
        }
        // Handled once: a rotation must not join or sign in again.
        intent.data = null
    }

    /** The core starts the flow; the browser it continues in is a Custom Tab. */
    private fun signIn() {
        lifecycleScope.launch { graph.model.signIn()?.let(::browse) }
    }

    /** The step of the sign-in the sign-in service could not be reached for, again; a new start goes on in the browser. */
    private fun retrySignIn() {
        lifecycleScope.launch { graph.model.retrySignIn()?.let(::browse) }
    }

    private fun browse(url: String) = CustomTabsIntent.Builder().build().launchUrl(this, Uri.parse(url))

    private companion object {
        const val SYNC_INTERVAL_MS = 30_000L
    }
}
