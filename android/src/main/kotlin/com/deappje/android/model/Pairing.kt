package com.deappje.android.model

import uniffi.deappje_core.ApprovalException
import uniffi.deappje_core.PairingException

/**
 * The holder's side of pairing by scan (docs/01-deappje/02-device.md, "By
 * QR scan"): the text a scan of another device's QR gave, or a pasted
 * code, goes to the core, which finds that device's key requests, checks
 * the key each carries against what the code says, and approves them all.
 * What the core refuses is said in words.
 */
suspend fun AppModel.approvePairing(scanned: String) = act {
    try {
        val approved = core.approvePairing(scanned.trim())
        refreshNow()
        val device = approved.firstOrNull()
        notice(
            if (device == null) {
                "Approved."
            } else {
                "Approved the ${device.platform} device with the code ${device.fingerprint}: it gets the keys of ${if (approved.size == 1) "one group" else "${approved.size} groups"} at its next sync."
            },
        )
    } catch (e: PairingException) {
        notice(pairingRefusal(e))
    }
}

/** Why a tap on Approve approved nothing, in words. */
internal fun approvalRefusal(e: ApprovalException): String = when (e) {
    is ApprovalException.Gone ->
        "That request is no longer waiting: another device answered it, or its device is gone."
    is ApprovalException.Changed ->
        "Not approved. The server now offers another device or key under that request (${e.offered}) than this screen showed (${e.shown}). Someone may be in between: look at the list again, and approve nothing whose code keeps changing."
    is ApprovalException.NeedsPairing ->
        "Nothing is shared with that device that its keys could be sealed under. Scan the square on its This device page, paste its code, or send it an invite link."
    is ApprovalException.Failed ->
        if (e.kind == "api" && e.code == "unavailable") "The server cannot be reached, so nothing was approved." else "Approving did not go through: ${e.detail}"
}

/** Why a scan approved nothing, in words. */
internal fun pairingRefusal(e: PairingException): String = when (e) {
    is PairingException.NotACode ->
        "That is not a device's code. Scan the square on the other device's This device page."
    is PairingException.NoRequest ->
        "That device has nothing waiting here: it has not asked for keys yet (it asks when the app is opened on it), it has them already, or it asks for groups this phone holds no key of."
    is PairingException.Mismatch ->
        "Not approved. The server offers another key for that device (${e.offered}) than the one its screen shows (${e.shown}). Someone may be in between: approve nothing for it."
    is PairingException.Failed ->
        if (e.kind == "api" && e.code == "unavailable") "The server cannot be reached, so nothing was approved. Scan again when it can." else "Approving did not go through: ${e.detail}"
}
