package com.deappje.android.screens

import com.deappje.android.FlakyNetwork
import com.deappje.android.HostCoreTest
import com.deappje.android.ORIGIN
import com.deappje.android.Phone
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.body
import com.deappje.android.model.AppModel
import com.deappje.android.model.ImageCodec
import com.deappje.android.model.Media
import com.deappje.android.model.MemoryPreferences
import com.deappje.android.model.PixelSize
import com.deappje.android.model.Screen
import com.deappje.android.model.UploadQuality
import com.deappje.android.model.addPhotos
import com.deappje.android.model.post
import com.deappje.android.model.setGroupUploadQuality
import com.deappje.android.model.setUploadQuality
import com.deappje.android.newGroup
import com.deappje.android.ofType
import java.time.ZoneOffset
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.ObjectBody

/**
 * Feature suite, "Screens", media: the resize to the upload quality and the
 * thumbnail's budget are the shell's arithmetic, tested here over a fixed
 * image with `javax.imageio` in the phone's codec's place. The picker and
 * the camera are the platform's and are not driven.
 */
class MediaFeatureTest : HostCoreTest() {
    private val world = World(20)

    private suspend fun app(phone: Phone, codec: ImageCodec, preferences: MemoryPreferences = MemoryPreferences()): AppModel =
        AppModel(phone.core, ORIGIN, "test", "software X25519", zone = ZoneOffset.UTC, images = codec, preferences = preferences).also { it.start() }

    @Test
    fun `F88 the size arithmetic`() {
        // The longer edge comes down to the quality's edge, the shape kept.
        assertEquals(PixelSize(1600, 1200), Media.fit(PixelSize(4000, 3000), 1600))
        assertEquals(PixelSize(1200, 1600), Media.fit(PixelSize(3000, 4000), 1600))
        assertEquals(PixelSize(1024, 1024), Media.fit(PixelSize(5000, 5000), 1024))
        // Rounded to the nearest pixel, the same on every device.
        assertEquals(PixelSize(1600, 1067), Media.fit(PixelSize(6000, 4000), 1600))
        assertEquals(PixelSize(320, 213), Media.fit(PixelSize(1600, 1067), 320))
        // An image that fits is never enlarged.
        assertEquals(PixelSize(800, 600), Media.fit(PixelSize(800, 600), 1600))
        assertEquals(PixelSize(1600, 900), Media.fit(PixelSize(1600, 900), 1600))
        // A sliver keeps a pixel.
        assertEquals(PixelSize(1600, 1), Media.fit(PixelSize(20000, 3), 1600))
        assertEquals(PixelSize(1, 320), Media.fit(PixelSize(2, 9000), 320))
        // Each quality's edge.
        assertEquals(listOf("Standard" to 1600, "High" to 2560, "Original" to null), UploadQuality.entries.map { it.name to it.maxEdge })
        assertEquals(UploadQuality.Standard, UploadQuality.DEFAULT)
    }

    @Test
    fun `F88 the thumbnail's budget`() {
        // A codec whose output is as big as it is told: the loop is the shell's.
        class Sized(val bytesFor: (PixelSize, Int) -> Int) : ImageCodec {
            val encodes = ArrayList<Pair<PixelSize, Int>>()

            override fun size(image: ByteArray): PixelSize? = PixelSize(4000, 3000)

            override fun jpeg(image: ByteArray, size: PixelSize, quality: Int): ByteArray {
                encodes += size to quality
                return ByteArray(bytesFor(size, quality))
            }
        }
        val fixed = PixelSize(320, 240)
        val image = ByteArray(1)

        // Under the budget at once: the fixed size, the best quality, one encode.
        val small = Sized { _, _ -> 20_000 }
        assertEquals(20_000, Media.thumbnail(small, image, PixelSize(4000, 3000)).size)
        assertEquals(listOf(fixed to 80), small.encodes)

        // Over it: the quality comes down a step at a time, the size stays, and exactly 64 KiB is allowed.
        val stepping = Sized { _, quality -> if (quality > 50) 70_000 else Media.THUMBNAIL_BYTES }
        assertEquals(Media.THUMBNAIL_BYTES, Media.thumbnail(stepping, image, PixelSize(4000, 3000)).size)
        assertEquals(listOf(fixed to 80, fixed to 70, fixed to 60, fixed to 50), stepping.encodes)

        // One byte over is over.
        val over = Sized { _, quality -> if (quality > 30) Media.THUMBNAIL_BYTES + 1 else 1_000 }
        assertEquals(1_000, Media.thumbnail(over, image, PixelSize(4000, 3000)).size)
        assertEquals(listOf(80, 70, 60, 50, 40, 30), over.encodes.map { it.second })

        // No quality fits at the fixed size: only then is it made smaller, a quarter at a time.
        val stubborn = Sized { size, _ -> size.width * size.height }
        val shrunk = Media.thumbnail(stubborn, image, PixelSize(4000, 3000))
        assertTrue(shrunk.size <= Media.THUMBNAIL_BYTES)
        assertEquals(PixelSize(240, 180), stubborn.encodes.last().first)
        assertEquals(listOf(PixelSize(320, 240), PixelSize(240, 180)), stubborn.encodes.map { it.first }.distinct())
        assertEquals(80, stubborn.encodes.last().second)

        // An image smaller than the fixed size is not enlarged for its thumbnail.
        val tiny = Sized { _, _ -> 500 }
        Media.thumbnail(tiny, image, PixelSize(100, 50))
        assertEquals(listOf(PixelSize(100, 50) to 80), tiny.encodes)
    }

    @Test
    fun `F88 media - picking an image makes a photo whose thumbnail is at most 64 KiB and whose full slot holds the image resized to the upload quality`() = runBlocking {
        val (userA, userB) = world.users()
        val network = FlakyNetwork(world.server)
        val a = world.phone(userA, transport = network)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val codec = ImageIoCodec()
        val preferences = MemoryPreferences()
        val appA = app(a, codec, preferences)
        appA.open(Screen.Group(g))
        fun group() = appA.state.value.group!!
        assertEquals(UploadQuality.Standard, appA.state.value.uploadQuality)
        assertNull(group().uploadQuality)

        // The fixed image: 2800 x 2100 of noise, far over a megabyte.
        val picked = ImageIoCodec.fixedImage(2800, 2100)
        assertTrue(picked.size > 1_000_000)

        // A post with the picked image: one photo under it, with when it was taken as the file said.
        codec.taken = 1_600_000_000_000
        appA.post("look", listOf(picked))
        assertNull(appA.state.value.notice)
        val row = group().posts.single().photos.single()
        assertEquals(1600 to 1200, row.width to row.height)
        // The thumbnail: a JPEG at the fixed size, within the budget, inside the object.
        assertTrue(row.thumbnail.size <= Media.THUMBNAIL_BYTES)
        val thumb = ImageIoCodec.decode(row.thumbnail)!!
        assertEquals(320 to 240, thumb.width to thumb.height)
        // The `full` slot holds the image resized to the upload quality, encrypted by the core.
        val file = row.full
        assertNotNull(file)
        assertEquals("full", file!!.slot)
        assertTrue(world.server.hasBlob("g/$g/o/${row.id}/full"))
        assertTrue(codec.encodes.contains(PixelSize(1600, 1200) to UploadQuality.Standard.jpegQuality))

        // The other phone reads the same photo and downloads what was uploaded.
        b.core.sync()
        val seen = body<ObjectBody.Photo>(b.core.readObject(g, row.id)).v1
        assertArrayEquals(row.thumbnail, seen.thumbnail)
        assertEquals(1_600_000_000_000, seen.takenAt)
        assertEquals(1_600_000_000_000, row.takenAtMs)
        assertEquals(1600u to 1200u, seen.width to seen.height)
        val downloaded = ImageIoCodec.decode(b.core.downloadFile(g, row.id, seen.full!!))!!
        assertEquals(1600 to 1200, downloaded.width to downloaded.height)

        // The group's own quality on this phone wins over the phone's; `Original` hands the file over as it was picked.
        appA.setUploadQuality(UploadQuality.High)
        appA.addPhotos(group().posts.single().id, listOf(picked))
        assertEquals(listOf(1600 to 1200, 2560 to 1920), group().posts.single().photos.map { it.width to it.height })
        appA.setGroupUploadQuality(UploadQuality.Original)
        assertEquals(UploadQuality.Original, group().uploadQuality)
        appA.addPhotos(group().posts.single().id, listOf(picked))
        val original = group().posts.single().photos.last()
        assertEquals(2800 to 2100, original.width to original.height)
        assertTrue(original.thumbnail.size <= Media.THUMBNAIL_BYTES)
        b.core.sync()
        assertArrayEquals(picked, b.core.downloadFile(g, original.id, original.full!!))
        assertEquals(3, ofType<ObjectBody.Photo>(b, g).size)

        // The choices are this phone's and are there the next time the app opens.
        assertEquals("High", preferences.get("upload_quality"))
        assertEquals("Original", preferences.get("upload_quality/$g"))
        val reopened = app(world.phone(userA, a.kept), codec, preferences)
        reopened.open(Screen.Group(g))
        assertEquals(UploadQuality.High, reopened.state.value.uploadQuality)
        assertEquals(UploadQuality.Original, reopened.state.value.group!!.uploadQuality)

        // A file that is no image is refused, and nothing is written for it.
        appA.addPhotos(group().posts.single().id, listOf("not an image".toByteArray()))
        assertEquals("That file is not an image this phone can read.", appA.state.value.notice)
        assertEquals(3, group().posts.single().photos.size)

        // An upload that does not go through leaves no photo behind without its file.
        appA.dismissNotice()
        network.uploadsFail = true
        appA.addPhotos(group().posts.single().id, listOf(picked))
        assertTrue(appA.state.value.notice, appA.state.value.notice!!.contains("unavailable"))
        network.uploadsFail = false
        appA.refresh()
        assertEquals(3, group().posts.single().photos.size)
        b.core.sync()
        assertEquals(3, ofType<ObjectBody.Photo>(b, g).size)
    }
}
