package com.deappje.android.model

import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import com.google.zxing.qrcode.encoder.Encoder

/** A QR code as its dark and light modules, without the quiet zone around it. */
class QrCode(val size: Int, private val modules: BooleanArray) {
    /** Whether the module in column [x] of row [y] is dark. */
    fun dark(x: Int, y: Int): Boolean = modules[y * size + x]

    /** The modules row by row, dark as true. */
    fun rows(): Array<BooleanArray> = Array(size) { y -> BooleanArray(size) { x -> dark(x, y) } }
}

/** The QR code that says exactly [text]. */
fun qrCode(text: String): QrCode {
    val matrix = Encoder.encode(text, ErrorCorrectionLevel.M).matrix
    val size = matrix.width
    return QrCode(size, BooleanArray(size * size) { i -> matrix.get(i % size, i / size).toInt() == 1 })
}

/** An invite made on this phone: what it grants, and its link as text and as a QR that says the same. */
class InviteState(
    /** The role the joiner gets: `member`, `viewer` or `admin`. */
    val role: String,
    /** When the link stops working; 0 for never. */
    val expiresAtMs: Long,
    /** How many may join through it; 0 for no limit. */
    val maxUses: Int,
    /** The link as it is shared: the part after # is the invite's secret and never reaches the server. */
    val link: String,
    val qr: QrCode,
)

/**
 * Makes an invite to the open group. The core creates it on the server and
 * puts its secret into the group's objects, which this syncs at once: a
 * joiner's request can only be vouched for by a holder who has the secret.
 */
suspend fun AppModel.createInvite(role: String = "member", validHours: Int? = null, maxUses: Int = 0) = act {
    val id = mutable.value.group?.id ?: return@act
    val expiresAtMs = validHours?.let { now() + it * 3_600_000L } ?: 0L
    val link = origin + core.createInvite(id, role, expiresAtMs, maxUses)
    refreshNow()
    inGroup { if (it.id == id) it.copy(invite = InviteState(role, expiresAtMs, maxUses, link, qrCode(link))) else it }
}
