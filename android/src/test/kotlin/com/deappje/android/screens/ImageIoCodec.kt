package com.deappje.android.screens

import com.deappje.android.model.ImageCodec
import com.deappje.android.model.PixelSize
import java.awt.RenderingHints
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.Random
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageWriteParam
import javax.imageio.stream.MemoryCacheImageOutputStream

/**
 * The image codec of the tests: `javax.imageio`, where the phone has
 * `BitmapFactory` (media/BitmapCodec.kt). It records every encode, so a
 * test reads what the shell's arithmetic asked for.
 */
class ImageIoCodec : ImageCodec {
    /** Every `jpeg` call so far: the size and the quality asked for. */
    val encodes = ArrayList<Pair<PixelSize, Int>>()

    /** When the test's pictures say they were taken; `javax.imageio` reads no camera metadata. */
    var taken: Long? = null

    override fun takenAt(image: ByteArray): Long? = taken

    override fun size(image: ByteArray): PixelSize? = decode(image)?.let { PixelSize(it.width, it.height) }

    override fun jpeg(image: ByteArray, size: PixelSize, quality: Int): ByteArray {
        encodes += size to quality
        val source = decode(image) ?: throw IllegalArgumentException("not an image")
        val scaled = BufferedImage(size.width, size.height, BufferedImage.TYPE_INT_RGB)
        scaled.createGraphics().apply {
            setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR)
            drawImage(source, 0, 0, size.width, size.height, null)
            dispose()
        }
        return encode(scaled, quality)
    }

    companion object {
        fun decode(image: ByteArray): BufferedImage? = ImageIO.read(ByteArrayInputStream(image))

        fun encode(image: BufferedImage, quality: Int): ByteArray {
            val writer = ImageIO.getImageWritersByFormatName("jpeg").next()
            val out = ByteArrayOutputStream()
            MemoryCacheImageOutputStream(out).use { stream ->
                writer.output = stream
                val params = writer.defaultWriteParam.apply {
                    compressionMode = ImageWriteParam.MODE_EXPLICIT
                    compressionQuality = quality / 100f
                }
                writer.write(null, IIOImage(image, null, null), params)
            }
            writer.dispose()
            return out.toByteArray()
        }

        /**
         * The fixed image of the media tests: [width] x [height] of seeded
         * noise over a gradient, the worst case for JPEG, as a JPEG file.
         */
        fun fixedImage(width: Int, height: Int, seed: Long = 7): ByteArray {
            val random = Random(seed)
            val image = BufferedImage(width, height, BufferedImage.TYPE_INT_RGB)
            for (y in 0 until height) {
                for (x in 0 until width) {
                    val noise = random.nextInt(256)
                    image.setRGB(x, y, (noise shl 16) or (((x * 255) / width) shl 8) or random.nextInt(256))
                }
            }
            return encode(image, 92)
        }
    }
}
