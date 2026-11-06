package com.deappje.android.media

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import com.deappje.android.model.ImageCodec
import com.deappje.android.model.PixelSize
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/**
 * The phone's image codec (model/Media.kt): `BitmapFactory` decodes, the
 * EXIF orientation is applied so every size is the one the photo is shown
 * at, and the result is a JPEG without the camera's metadata. What size and
 * what quality is not decided here.
 */
object BitmapCodec : ImageCodec {
    override fun size(image: ByteArray): PixelSize? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(image, 0, image.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        return if (turned(orientation(image))) PixelSize(bounds.outHeight, bounds.outWidth) else PixelSize(bounds.outWidth, bounds.outHeight)
    }

    override fun jpeg(image: ByteArray, size: PixelSize, quality: Int): ByteArray {
        val orientation = orientation(image)
        // The size as the file stores it, before the orientation is applied.
        val stored = if (turned(orientation)) PixelSize(size.height, size.width) else size
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(image, 0, image.size, bounds)
        // Decode at the largest power-of-two reduction that still covers the target: a 12 MP photo never sits whole in memory for a thumbnail.
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= stored.width && bounds.outHeight / (sample * 2) >= stored.height) sample *= 2
        val decoded = BitmapFactory.decodeByteArray(image, 0, image.size, BitmapFactory.Options().apply { inSampleSize = sample })
            ?: throw IllegalArgumentException("not an image")
        val scaled = Bitmap.createScaledBitmap(decoded, stored.width, stored.height, true)
        val matrix = matrix(orientation)
        val upright = if (matrix == null) scaled else Bitmap.createBitmap(scaled, 0, 0, scaled.width, scaled.height, matrix, true)
        val out = ByteArrayOutputStream()
        upright.compress(Bitmap.CompressFormat.JPEG, quality, out)
        for (bitmap in setOf(decoded, scaled, upright)) bitmap.recycle()
        return out.toByteArray()
    }

    override fun takenAt(image: ByteArray): Long? = try {
        val exif = ExifInterface(ByteArrayInputStream(image))
        exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)?.let { written ->
            val local = LocalDateTime.parse(written.trim(), EXIF_TIME)
            // The camera writes its wall clock, and since a few years the offset it was at; without one, the phone's zone stands in.
            val offset = exif.getAttribute(ExifInterface.TAG_OFFSET_TIME_ORIGINAL)?.let { runCatching { ZoneOffset.of(it.trim()) }.getOrNull() }
            (if (offset != null) local.toInstant(offset) else local.atZone(ZoneId.systemDefault()).toInstant()).toEpochMilli()
        }
    } catch (_: Exception) {
        null
    }

    private val EXIF_TIME = DateTimeFormatter.ofPattern("yyyy:MM:dd HH:mm:ss")

    private fun orientation(image: ByteArray): Int = try {
        ExifInterface(ByteArrayInputStream(image)).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
    } catch (_: Exception) {
        ExifInterface.ORIENTATION_NORMAL
    }

    /** Whether the orientation swaps width and height. */
    private fun turned(orientation: Int): Boolean = when (orientation) {
        ExifInterface.ORIENTATION_ROTATE_90, ExifInterface.ORIENTATION_ROTATE_270, ExifInterface.ORIENTATION_TRANSPOSE, ExifInterface.ORIENTATION_TRANSVERSE -> true
        else -> false
    }

    private fun matrix(orientation: Int): Matrix? = when (orientation) {
        ExifInterface.ORIENTATION_ROTATE_90 -> Matrix().apply { postRotate(90f) }
        ExifInterface.ORIENTATION_ROTATE_180 -> Matrix().apply { postRotate(180f) }
        ExifInterface.ORIENTATION_ROTATE_270 -> Matrix().apply { postRotate(270f) }
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> Matrix().apply { postScale(-1f, 1f) }
        ExifInterface.ORIENTATION_FLIP_VERTICAL -> Matrix().apply { postScale(1f, -1f) }
        ExifInterface.ORIENTATION_TRANSPOSE -> Matrix().apply { postRotate(90f); postScale(-1f, 1f) }
        ExifInterface.ORIENTATION_TRANSVERSE -> Matrix().apply { postRotate(270f); postScale(-1f, 1f) }
        else -> null
    }
}
