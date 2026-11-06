package com.deappje.android.preview

import android.content.Intent
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import com.deappje.android.model.AppModel
import com.deappje.android.model.GroupPage
import com.deappje.android.model.RefusedRow
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.openAlbum
import com.deappje.android.model.openList
import com.deappje.android.model.openNote
import com.deappje.android.model.openPhoto
import com.deappje.android.model.openPool
import com.deappje.android.model.showPage
import com.deappje.android.model.showSection
import com.deappje.android.ui.DeappjeApp
import com.deappje.android.ui.DeappjeTheme
import com.deappje.android.ui.RefusedDialog
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * The app's screens over the core's in-memory server, with a group that
 * has something in every section: what a person looks at while working on
 * a screen, with no network, no sign-in and no account (android/README.md,
 * "Looking at the screens").
 *
 *     adb shell am start -n com.deappje.android.preview/.PreviewActivity --es section Chat
 *     adb shell am start -n com.deappje.android.preview/.PreviewActivity --es page Members --es as viewer
 *
 * `--es section <name>` opens the group on that section, `--es page
 * Members|Invite|Settings` on a page beside them, `--es open
 * album|photo|list|note|pool` what a tap in the section leads to,
 * `--es screen Approvals|ThisDevice|Groups` a screen outside the group,
 * `--es as viewer` shows everything as the group's viewer sees it,
 * `--ez offline true` takes the network away (and `false` gives it back),
 * and `--es show refused` puts up the dialog a sync's refused writes are
 * told in. Without any, the groups list.
 */
class PreviewActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        PreviewWorld.start(applicationContext)
        setContent {
            DeappjeTheme {
                val world by PreviewWorld.ready.collectAsState()
                val failure by PreviewWorld.failure.collectAsState()
                val shown = world
                when {
                    failure != null -> Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) { Text("The preview could not be made: $failure") }
                    shown == null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text("Making a group") }
                    else -> {
                        val viewer by PreviewWorld.asViewer.collectAsState()
                        val model = if (viewer) shown.viewer else shown.me
                        DeappjeApp(model, { block -> PreviewWorld.run(model, block) }, onSignIn = {})
                        val refused by PreviewWorld.refusedSample.collectAsState()
                        if (refused) RefusedDialog(REFUSED_SAMPLE) { PreviewWorld.refusedSample.value = false }
                    }
                }
            }
        }
        go(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        go(intent)
    }

    /** Opens what the launch asked for, once the group is made. */
    private fun go(intent: Intent?) {
        val extras = intent?.extras ?: return
        lifecycleScope.launch {
            val world = PreviewWorld.ready.filterNotNull().first()
            val viewer = extras.getString("as") == "viewer"
            PreviewWorld.asViewer.value = viewer
            val model = if (viewer) world.viewer else world.me
            PreviewWorld.refusedSample.value = extras.getString("show") == "refused"
            PreviewWorld.run(model) {
                if (extras.containsKey("offline")) {
                    PreviewWorld.offline(extras.getBoolean("offline"))
                    refresh()
                }
                when (extras.getString("screen")) {
                    "Approvals" -> open(Screen.Approvals)
                    "ThisDevice" -> open(Screen.ThisDevice)
                    "Groups" -> open(Screen.Groups)
                    else -> if (extras.containsKey("section") || extras.containsKey("page") || extras.containsKey("open")) {
                        open(Screen.Group(world.group))
                        extras.getString("section")?.let { name -> Section.entries.firstOrNull { it.name == name }?.let { showSection(it) } }
                        extras.getString("page")?.let { name -> GroupPage.entries.firstOrNull { it.name == name }?.let { showPage(it) } }
                        // A section's rows are read when it is shown: show it, then open what is in it.
                        when (extras.getString("open")) {
                            "album" -> { showSection(Section.Photos); state.value.group?.albums?.firstOrNull { it.photos.isNotEmpty() }?.let { openAlbum(it.id) } }
                            "photo" -> { showSection(Section.Photos); state.value.group?.albums?.flatMap { it.photos }?.firstOrNull()?.let { openPhoto(it.id) } }
                            "list" -> { showSection(Section.Lists); state.value.group?.lists?.firstOrNull()?.let { openList(it.id) } }
                            "note" -> { showSection(Section.Notes); state.value.group?.notes?.firstOrNull()?.let { openNote(it.id) } }
                            "pool" -> { showSection(Section.Money); state.value.group?.pools?.firstOrNull()?.let { openPool(it.id) } }
                        }
                    }
                }
            }
        }
    }
}

private val REFUSED_SAMPLE = listOf(
    RefusedRow("1", "", "Family", "create", "post", "Who is bringing the tent on Friday? I can take the stove and the two big pans.", "permission_denied: a viewer writes nothing"),
    RefusedRow("2", "", "Family", "edit", "list", "Groceries for the weekend", "permission_denied: a viewer writes nothing"),
    RefusedRow("3", "", "Family", "delete", "post", null, "permission_denied: a viewer writes nothing"),
)

/** A model's call, launched off the main thread as the app launches them; a fault is said and logged. */
internal fun PreviewWorld.run(model: AppModel, block: suspend AppModel.() -> Unit): Job =
    scope.launch(CoroutineExceptionHandler { _, e ->
        Log.e("deappje-preview", "a call into the model failed", e)
        model.notice("Something went wrong: ${e.message ?: e.javaClass.simpleName}")
    }) { model.block() }

internal val PreviewWorld.scope: CoroutineScope get() = previewScope

private val previewScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
