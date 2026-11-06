package com.deappje.android.model

import kotlinx.coroutines.flow.update

/**
 * What a photo is resized to before the core encrypts it: it sets what
 * everyone gets, since the uploaded bytes are the file. The three are the
 * same on every shell (docs/01-deappje/07-shells.md, "What every shell
 * writes the same"): standard and high are re-encoded as JPEG, which drops
 * what the camera wrote into the file (where and when it was taken);
 * original hands the file over whole, and the setting says so.
 */
enum class UploadQuality(val title: String, val maxEdge: Int?, val jpegQuality: Int) {
    Standard("Standard (1600 px)", 1600, 82),
    High("High (2560 px)", 2560, 88),
    Original("Original (the file as it is, with where and when it was taken)", null, 100),
    ;

    companion object {
        val DEFAULT = Standard

        fun named(name: String?): UploadQuality? = entries.firstOrNull { it.name == name }
    }
}

/** An image's size in pixels. */
data class PixelSize(val width: Int, val height: Int)

/**
 * The platform's image codec, the one thing media needs that plain Kotlin
 * has not: Android's `BitmapFactory` in the app, `javax.imageio` in the
 * tests. The arithmetic and the budget below are the shell's and run over
 * either.
 */
interface ImageCodec {
    /** The size an image is shown at (its orientation applied), or null when the bytes are no image this platform reads. */
    fun size(image: ByteArray): PixelSize?

    /** The image upright, scaled to exactly [size], as a JPEG at [quality] (1 to 100). */
    fun jpeg(image: ByteArray, size: PixelSize, quality: Int): ByteArray

    /** When the picture was taken, as the camera wrote it into the file; null when the file does not say. */
    fun takenAt(image: ByteArray): Long? = null
}

/** A photo ready for the core: the file for the `full` slot, and the thumbnail that travels in the object. */
class PreparedImage(val full: ByteArray, val size: PixelSize, val thumbnail: ByteArray, val takenAtMs: Long? = null)

/**
 * Media (docs/01-deappje/07-shells.md, "Media"): wherever a photo is
 * attached, the shell resizes it to the upload quality and makes the
 * thumbnail (at most 64 KiB, at a fixed size) before the core gets either.
 */
object Media {
    /** The most a thumbnail may be: it lives inside the object's value (06-object-types.md). */
    const val THUMBNAIL_BYTES = 64 * 1024

    /** The fixed size of a thumbnail: its longer edge, the other following the image's shape. */
    const val THUMBNAIL_EDGE = 320

    /** The JPEG qualities a thumbnail is tried at, best first. */
    val THUMBNAIL_QUALITIES: List<Int> = listOf(80, 70, 60, 50, 40, 30)

    /** The smallest edge the budget ever falls back to. */
    private const val SMALLEST_EDGE = 32

    /**
     * [size] scaled to fit a square of [maxEdge], its shape kept. An image
     * that already fits is not enlarged, and no side falls below one pixel.
     */
    fun fit(size: PixelSize, maxEdge: Int): PixelSize {
        require(size.width > 0 && size.height > 0) { "an image has a size" }
        require(maxEdge > 0) { "the edge to fit is positive" }
        val longer = maxOf(size.width, size.height)
        if (longer <= maxEdge) return size
        // Integer arithmetic, rounded to nearest: the same answer on every device.
        fun scaled(side: Int): Int = ((side.toLong() * maxEdge + longer / 2) / longer).toInt().coerceAtLeast(1)
        return PixelSize(scaled(size.width), scaled(size.height))
    }

    /**
     * The thumbnail of an image of [size]: at the fixed edge, at the best
     * quality that fits the budget. Only an image no quality brings under
     * the budget is made smaller, a quarter at a time.
     */
    fun thumbnail(codec: ImageCodec, image: ByteArray, size: PixelSize): ByteArray {
        var edge = THUMBNAIL_EDGE
        while (true) {
            val target = fit(size, edge)
            for (quality in THUMBNAIL_QUALITIES) {
                val bytes = codec.jpeg(image, target, quality)
                if (bytes.size <= THUMBNAIL_BYTES) return bytes
            }
            check(edge > SMALLEST_EDGE) { "no thumbnail of this image fits in $THUMBNAIL_BYTES bytes" }
            edge = edge * 3 / 4
        }
    }

    /** The image as it is uploaded at [quality], and its thumbnail; null when the bytes are no image. */
    fun prepare(codec: ImageCodec, image: ByteArray, quality: UploadQuality): PreparedImage? {
        val size = codec.size(image) ?: return null
        val edge = quality.maxEdge
        val (full, fullSize) = if (edge == null) {
            image to size
        } else {
            val target = fit(size, edge)
            codec.jpeg(image, target, quality.jpegQuality) to target
        }
        // When it was taken goes into the photo's value, read here: a re-encoded file no longer says.
        return PreparedImage(full, fullSize, thumbnail(codec, image, size), codec.takenAt(image))
    }
}

/**
 * What this phone remembers that is the shell's own and no object: the
 * upload quality, per device and per group. A file beside the store in the
 * app, memory in a test.
 */
interface Preferences {
    fun get(key: String): String?

    /** Keeps [value] under [key]; null forgets it. */
    fun set(key: String, value: String?)

    /** The keys kept that start with [prefix], in order. */
    fun keys(prefix: String): List<String>
}

class MemoryPreferences : Preferences {
    private val values = HashMap<String, String>()

    @Synchronized override fun get(key: String): String? = values[key]

    @Synchronized override fun set(key: String, value: String?) {
        if (value == null) values.remove(key) else values[key] = value
    }

    @Synchronized override fun keys(prefix: String): List<String> = values.keys.filter { it.startsWith(prefix) }.sorted()
}

internal const val PREF_UPLOAD_QUALITY = "upload_quality"

internal fun groupQualityKey(groupId: String) = "$PREF_UPLOAD_QUALITY/$groupId"

/** The upload quality in force in a group: the group's own choice on this phone, or the phone's. */
internal fun AppModel.uploadQuality(groupId: String): UploadQuality =
    UploadQuality.named(preferences.get(groupQualityKey(groupId))) ?: UploadQuality.named(preferences.get(PREF_UPLOAD_QUALITY)) ?: UploadQuality.DEFAULT

/** This phone's default upload quality. */
fun AppModel.setUploadQuality(quality: UploadQuality) {
    preferences.set(PREF_UPLOAD_QUALITY, quality.name)
    mutable.update { it.copy(uploadQuality = quality) }
}

/** The open group's upload quality on this phone; null follows the phone's default again. */
fun AppModel.setGroupUploadQuality(quality: UploadQuality?) {
    val id = mutable.value.group?.id ?: return
    preferences.set(groupQualityKey(id), quality?.name)
    inGroup { it.copy(uploadQuality = quality) }
}
