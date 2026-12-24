package com.deappje.android.location

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import com.deappje.android.model.AppModel
import com.deappje.android.model.Fix
import com.deappje.android.model.PositionAccess
import com.deappje.android.model.Positioning
import com.deappje.android.model.SharingRow
import com.deappje.android.model.locationFix
import com.deappje.android.model.stopAllSharing

/**
 * The model's [Positioning] on a phone (docs/01-deappje/08-map.md, L9):
 * the platform's `LocationManager`, its GPS and network providers, in
 * [LocationService], a foreground service of type location with its own
 * notification. Not Google's fused provider, which sends what the phone
 * hears to Google, and nothing of Play services.
 *
 * The model starts and stops it; the service, which the system starts
 * apart from this object, finds it as [current] and hands what it learns
 * back through [run]: one per process.
 */
class PlatformPositioning(context: Context, private val run: (suspend AppModel.() -> Unit) -> Unit) : Positioning {
    private val context = context.applicationContext

    /** What it was last started with: what the service's notification says, and when it asks the model again. */
    @Volatile internal var sharing: List<SharingRow> = emptyList()
        private set

    /** The service while it runs. */
    @Volatile internal var service: LocationService? = null

    init {
        current = this
    }

    override fun access(): PositionAccess {
        val fine = granted(Manifest.permission.ACCESS_FINE_LOCATION)
        if (!fine && !granted(Manifest.permission.ACCESS_COARSE_LOCATION)) return PositionAccess.Refused
        val manager = context.getSystemService(LocationManager::class.java) ?: return PositionAccess.Off
        if (!LocationManagerCompat.isLocationEnabled(manager) || providers(manager, fine).isEmpty()) return PositionAccess.Off
        return PositionAccess.Allowed
    }

    override val on: Boolean get() = sharing.isNotEmpty()

    override fun start(sharing: List<SharingRow>) {
        val running = service
        // The model says what is shared after every sync; the service hears of it only when it changed.
        if (running != null && sharing == this.sharing) return
        this.sharing = sharing
        if (running != null) {
            running.update()
            return
        }
        try {
            ContextCompat.startForegroundService(context, Intent(context, LocationService::class.java))
        } catch (e: IllegalStateException) {
            // The system lets a foreground service start only while the app is in view (ForegroundServiceStartNotAllowedException);
            // the model asks again at the next refresh it makes in view.
            this.sharing = emptyList()
            Log.w(TAG, "positioning did not start", e)
        }
    }

    override fun stop() {
        sharing = emptyList()
        // Forgotten at once: a start that follows makes a new service rather than telling the one that is going.
        service = null
        context.stopService(Intent(context, LocationService::class.java))
    }

    /** A fix the service took: the core decides what it writes. */
    internal fun fix(fix: Fix) = run { locationFix(fix) }

    /** The first end among the shares came: a refresh ends what is due, and stops the service when nothing is left. */
    internal fun due() = run { refresh() }

    /** The notification's Stop. */
    internal fun stopAsked() = run { stopAllSharing() }

    internal fun granted(permission: String) = ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    companion object {
        private const val TAG = "deappje"

        /** The positioning of this process, for the service the system starts. */
        @Volatile internal var current: PlatformPositioning? = null
            private set

        /** The providers fixes come from: GPS when the precise location is allowed, the network's always, of those the phone has and has on. */
        internal fun providers(manager: LocationManager, fine: Boolean): List<String> =
            listOfNotNull(LocationManager.GPS_PROVIDER.takeIf { fine }, LocationManager.NETWORK_PROVIDER)
                .filter { it in manager.allProviders && manager.isProviderEnabled(it) }
    }
}
