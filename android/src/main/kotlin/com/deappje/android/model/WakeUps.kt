package com.deappje.android.model

import uniffi.deappje_core.Uuid

/** What a wake-up makes the shell do: the calls it makes anyway on the foreground and on a timer. */
interface WakeUpTarget {
    /** One sync of everything. */
    suspend fun sync()

    /** Re-reads the key requests this device may approve, and shows them. */
    suspend fun pendingKeyRequests()

    /** A holder pushed history for this device's request. */
    suspend fun historyReady(requestId: Uuid, throughSeq: Long, complete: Boolean)
}

/**
 * The push dispatcher (core/AGENTS.md, "Wake-ups"). A push is a hurry-up,
 * never a message: its payload is a string map with a `reason` and ids
 * (nanoservices/device/src/push.rs), and every reason maps to a call the
 * shell makes anyway. A dropped push loses nothing, so a payload this
 * dispatcher cannot read is ignored: an unknown reason silently (a newer
 * server may know more), a malformed one with a line in the log.
 */
class WakeUps(private val target: WakeUpTarget, private val log: (String) -> Unit = {}) {
    /** Acts on one payload; the answer is whether it led to a call. */
    suspend fun dispatch(payload: Map<String, String>): Boolean {
        when (val reason = payload["reason"]) {
            HEAD, KEYS, ROTATE, HISTORY -> target.sync()
            KEY_REQUEST -> target.pendingKeyRequests()
            HISTORY_READY -> {
                val requestId = payload["request_id"]?.takeIf(UUID::matches)
                val throughSeq = payload["through_seq"]?.toLongOrNull()
                val complete = payload["complete"]?.toBooleanStrictOrNull()
                if (requestId == null || throughSeq == null || complete == null) {
                    log("wake-up ignored: a malformed history_ready payload, keys ${payload.keys.sorted()}")
                    return false
                }
                target.historyReady(requestId, throughSeq, complete)
                target.sync()
            }
            null -> {
                log("wake-up ignored: a payload without a reason, keys ${payload.keys.sorted()}")
                return false
            }
            else -> {
                // Not ours to understand: a reason a newer server added.
                if (reason.isBlank()) log("wake-up ignored: an empty reason")
                return false
            }
        }
        return true
    }

    companion object {
        const val HEAD = "head"
        const val KEY_REQUEST = "key_request"
        const val KEYS = "keys"
        const val ROTATE = "rotate"
        const val HISTORY = "history"
        const val HISTORY_READY = "history_ready"

        private val UUID = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
    }
}
