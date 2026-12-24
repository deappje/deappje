package com.deappje.android

import android.app.Application
import android.content.Context
import android.util.Log
import com.deappje.android.keystore.DeviceKeys
import com.deappje.android.keystore.KeystoreKeys
import com.deappje.android.calendar.ProviderCalendar
import com.deappje.android.location.PlatformPositioning
import com.deappje.android.media.BitmapCodec
import com.deappje.android.model.AppModel
import com.deappje.android.model.KeptFiles
import com.deappje.android.model.PhoneCalendar
import com.deappje.android.model.Preferences
import com.deappje.android.model.WakeUps
import com.deappje.android.push.FirebasePush
import com.deappje.android.push.PushTokenSource
import com.deappje.android.shell.DirectoryFiles
import com.deappje.android.shell.EncryptedFileSecrets
import com.deappje.android.shell.FilePreferences
import com.deappje.android.shell.FileStorage
import com.deappje.android.shell.OkHttpTransport
import com.deappje.android.shell.SecureRandomSource
import com.deappje.android.shell.SystemClock
import java.io.File
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import uniffi.deappje_core.Core

/** The process: one [AppGraph], and in it the one [Core] every screen uses. */
class DeappjeApplication : Application() {
    lateinit var graph: AppGraph
        private set

    override fun onCreate() {
        super.onCreate()
        graph = AppGraph.open(this)
    }
}

/**
 * The core over this phone's seams (docs/01-deappje/01-architecture.md, "The
 * shells"), and over it the one [AppModel] the screens draw and a wake-up
 * reaches whether an activity is there or not. The store and the secrets
 * live under the no-backup files directory: they are this device's, whose
 * key never changes, and must not follow a backup onto another.
 */
class AppGraph(context: Context, val core: Core, val deviceKeyBackend: String, val push: PushTokenSource, preferences: Preferences, phoneCalendar: PhoneCalendar, files: KeptFiles) {
    /** The phone's positioning, for sharing a position: what its service takes goes to the model as one of its calls. */
    private val positioning = PlatformPositioning(context) { block -> run(block) }

    val model = AppModel(
        core,
        Environment.BASE_URL,
        Environment.NAME,
        deviceKeyBackend,
        images = BitmapCodec,
        preferences = preferences,
        files = files,
        phoneCalendar = phoneCalendar,
        log = { Log.w(TAG, it) },
        positioning = positioning,
    )

    /** The push dispatcher: a wake-up is a call the model makes anyway (core/AGENTS.md, "Wake-ups"). */
    val wakeUps = WakeUps(model) { Log.w(TAG, it) }

    /**
     * Where every call into the model runs: off the main thread, since the
     * core seals, opens and writes its store inside the call, and for as
     * long as the process, so a write a tap started outlives a rotation.
     */
    private val scope = CoroutineScope(
        SupervisorJob() + Dispatchers.Default + CoroutineExceptionHandler { _, e ->
            // The model turns what the core refuses into a notice; anything else is a fault, said and logged, never a crash.
            Log.e(TAG, "a call into the model failed", e)
            model.notice("Something went wrong: ${e.message ?: e.javaClass.simpleName}")
        },
    )

    init {
        run { start() }
        push.tokens { provider, token -> run { pushToken(provider, token) } }
    }

    /** One operation of the model, launched; the model keeps them in order. */
    fun run(block: suspend AppModel.() -> Unit): Job = scope.launch { model.block() }

    companion object {
        private const val TAG = "deappje"

        fun open(context: Context): AppGraph {
            val random = SecureRandomSource()
            val secrets = EncryptedFileSecrets(File(context.noBackupFilesDir, "secrets"), KeystoreKeys.secretsKey())
            val device = DeviceKeys.open(secrets, random)
            val storage = FileStorage(File(context.noBackupFilesDir, "store"))
            val core = Core(OkHttpTransport(), storage, secrets, device.key, random, SystemClock(), Environment.BASE_URL)
            return AppGraph(context, core, device.backend, FirebasePush.orNone(context), FilePreferences(File(context.noBackupFilesDir, "preferences")), ProviderCalendar(context.applicationContext), DirectoryFiles(File(context.noBackupFilesDir, "files")))
        }
    }
}
