package com.deappje.android.location

import android.Manifest
import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.LocationListener
import android.location.LocationManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import com.deappje.android.model.Fix
import com.deappje.android.model.SharingRow
import com.deappje.android.ui.sharingLine

/**
 * Takes the phone's position while it is shared: a foreground service of
 * type location, started while the app is in view, so it goes on taking
 * fixes behind the screen with the while-in-use permission alone. Its
 * notification says with whom and until when, with a Stop.
 *
 * Every fix of the GPS and network providers goes to the model as it comes:
 * which of them are written is the core's to decide (L4), so nothing here
 * asks the platform for an interval or a distance of its own. At the first
 * end among the shares the model is asked to refresh, which ends what is
 * due and stops this service when nothing is left.
 */
class LocationService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var positioning: PlatformPositioning? = null
    private var listening = false

    private val listener = LocationListener { location ->
        val accuracy = if (location.hasAccuracy()) location.accuracy.toDouble() else 0.0
        positioning?.fix(Fix(location.latitude, location.longitude, accuracy, location.time))
    }

    private val ends = Runnable { positioning?.due() }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val positioning = PlatformPositioning.current
        // Said first: a service started in the foreground has seconds to show its notification.
        try {
            ServiceCompat.startForeground(this, NOTIFICATION, notification(positioning?.sharing.orEmpty()), ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        } catch (e: RuntimeException) {
            // The location permission was taken away meanwhile: no position is taken.
            Log.w(TAG, "the location service could not start", e)
            stopSelf()
            return START_NOT_STICKY
        }
        if (positioning == null || positioning.sharing.isEmpty()) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_STOP) {
            // The model stops every share, and with that this service.
            positioning.stopAsked()
            return START_NOT_STICKY
        }
        this.positioning = positioning
        positioning.service = this
        update()
        listen(positioning)
        // Not restarted by the system after the process went: the app starts it again once it is in view.
        return START_NOT_STICKY
    }

    /** What is shared changed: the notification says it, and the first end is when the model is asked again. */
    internal fun update() {
        handler.post {
            val sharing = positioning?.sharing.orEmpty()
            if (sharing.isEmpty()) return@post
            try {
                NotificationManagerCompat.from(this).notify(NOTIFICATION, notification(sharing))
            } catch (e: SecurityException) {
                // No leave to post notifications: the service's own still shows in the system's list of running apps.
            }
            handler.removeCallbacks(ends)
            // A second after the end, so the core, asked then, has the share past it.
            handler.postDelayed(ends, (sharing.minOf { it.untilMs } - System.currentTimeMillis()).coerceAtLeast(0) + 1_000)
        }
    }

    private fun listen(positioning: PlatformPositioning) {
        if (listening) return
        val manager = getSystemService(LocationManager::class.java) ?: return
        val providers = PlatformPositioning.providers(manager, positioning.granted(Manifest.permission.ACCESS_FINE_LOCATION))
        for (provider in providers) {
            try {
                manager.requestLocationUpdates(provider, 0L, 0f, listener, Looper.getMainLooper())
                listening = true
            } catch (e: SecurityException) {
                Log.w(TAG, "no fixes from $provider", e)
            }
        }
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        getSystemService(LocationManager::class.java)?.removeUpdates(listener)
        listening = false
        if (positioning?.service === this) positioning?.service = null
        positioning = null
        super.onDestroy()
    }

    private fun notification(sharing: List<SharingRow>): Notification {
        val notifications = NotificationManagerCompat.from(this)
        notifications.createNotificationChannel(
            NotificationChannelCompat.Builder(CHANNEL, NotificationManagerCompat.IMPORTANCE_LOW).setName("Sharing your position").build(),
        )
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let { PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE) }
        val stop = PendingIntent.getService(this, 1, Intent(this, LocationService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        val text = sharing.joinToString("\n") { sharingLine(it) }.ifEmpty { "Sharing your position" }
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle("Your position is shared")
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .addAction(0, "Stop", stop)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    private companion object {
        const val TAG = "deappje"
        const val CHANNEL = "sharing"
        const val NOTIFICATION = 1
        const val ACTION_STOP = "com.deappje.android.location.STOP"
    }
}
