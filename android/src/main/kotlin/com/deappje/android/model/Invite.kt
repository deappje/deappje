package com.deappje.android.model

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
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

/**
 * Reads a QR code out of a picture given as its brightness, row by row
 * (a camera frame's first plane is exactly that): the text it says, or
 * null when there is none to be read. Decoded here, by ZXing: no service
 * of anyone's sees the picture.
 */
fun readQr(luminance: ByteArray, width: Int, height: Int): String? {
    if (width <= 0 || height <= 0 || luminance.size < width * height) return null
    val source = PlanarYUVLuminanceSource(luminance, width, height, 0, 0, width, height, false)
    val hints = mapOf(DecodeHintType.TRY_HARDER to true, DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE))
    // A sharp picture first; a dim or uneven one is often read by the other way of telling dark from light.
    for (bitmap in listOf(BinaryBitmap(HybridBinarizer(source)), BinaryBitmap(GlobalHistogramBinarizer(source)))) {
        try {
            return QRCodeReader().decode(bitmap, hints).text
        } catch (_: ReaderException) {
            // Not in this picture, this way.
        }
    }
    return null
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
