package com.deappje.android.push

import android.content.Context
import android.util.Log
import com.deappje.android.DeappjeApplication
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The push token from Firebase Cloud Messaging. Firebase is started here,
 * from the build's values ([FirebaseConfig], android/firebase.bzl), and
 * nowhere else: there is no google-services.json and nothing starts by
 * itself (AndroidManifest.xml). The token is asked for when the app wants
 * it; Firebase tells [PushService] when it changes.
 */
class FirebasePush private constructor(context: Context) : PushTokenSource {
    init {
        if (FirebaseApp.getApps(context).isEmpty()) {
            FirebaseApp.initializeApp(
                context,
                FirebaseOptions.Builder()
                    .setProjectId(FirebaseConfig.PROJECT_ID)
                    .setApplicationId(FirebaseConfig.APPLICATION_ID)
                    .setApiKey(FirebaseConfig.API_KEY)
                    .setGcmSenderId(FirebaseConfig.SENDER_ID)
                    .build(),
            )
        }
    }

    override fun tokens(onToken: (provider: String, token: String) -> Unit) {
        FirebaseMessaging.getInstance().token
            .addOnSuccessListener { token -> onToken(PROVIDER, token) }
            .addOnFailureListener { e -> Log.w(TAG, "no push token: $e") }
    }

    companion object {
        /** What `setPushToken` calls this provider (nanoservices/device). */
        const val PROVIDER = "fcm"

        private const val TAG = "deappje"

        /** Firebase's source when the build was given a project, [NoPush] when it was not or Firebase will not start. */
        fun orNone(context: Context): PushTokenSource {
            if (!FirebaseConfig.present) return NoPush
            return try {
                FirebasePush(context.applicationContext)
            } catch (e: RuntimeException) {
                Log.w(TAG, "push is off: Firebase did not start: $e")
                NoPush
            }
        }
    }
}

/**
 * Where a push arrives: the message entry point of the wake-up dispatcher
 * (model/WakeUps.kt). A data message's string map is the payload `device`
 * sent (nanoservices/device/src/push.rs); the dispatcher turns its reason
 * into the call the shell makes anyway. The work is done before this
 * returns, which is as long as the system keeps the process for a message.
 */
class PushService : FirebaseMessagingService() {
    private val graph get() = (application as DeappjeApplication).graph

    override fun onMessageReceived(message: RemoteMessage) {
        val payload = message.data
        runBlocking {
            withTimeoutOrNull(WAKE_UP_BUDGET_MS) { graph.wakeUps.dispatch(payload) }
                ?: Log.w(TAG, "a wake-up ran out of time; the next foreground sync does its work")
        }
    }

    override fun onNewToken(token: String) {
        graph.run { pushToken(FirebasePush.PROVIDER, token) }
    }

    private companion object {
        const val TAG = "deappje"

        /** Under the twenty seconds the system gives a message's handling. */
        const val WAKE_UP_BUDGET_MS = 15_000L
    }
}
