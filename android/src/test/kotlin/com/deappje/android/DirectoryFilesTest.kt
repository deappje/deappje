package com.deappje.android

import com.deappje.android.shell.DirectoryFiles
import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The files a phone keeps as they are: there after a reopen, replaced whole, gone with their group and with the account. */
class DirectoryFilesTest {
    @Test
    fun aReopenedDirectoryHoldsWhatWasKept() {
        val root = Files.createTempDirectory("kept").resolve("nested/files").toFile()
        val first = DirectoryFiles(root)
        assertNull(first.get("g1", "o1", "full"))
        first.put("g1", "o1", "full", byteArrayOf(1, 2, 3))
        first.put("g1", "o2", "file", byteArrayOf(4))
        first.put("g2", "o1", "full", byteArrayOf(5, 6))
        first.put("g1", "o1", "full", byteArrayOf(7, 8, 9, 10))

        val again = DirectoryFiles(root)
        assertArrayEquals(byteArrayOf(7, 8, 9, 10), again.get("g1", "o1", "full"))
        assertArrayEquals(byteArrayOf(4), again.get("g1", "o2", "file"))
        assertArrayEquals(byteArrayOf(5, 6), again.get("g2", "o1", "full"))
        assertNull(again.get("g1", "o1", "file"))

        // A group that is left or forgotten takes its files along, and only its own.
        again.forget("g1")
        assertNull(again.get("g1", "o1", "full"))
        assertNull(again.get("g1", "o2", "file"))
        assertArrayEquals(byteArrayOf(5, 6), DirectoryFiles(root).get("g2", "o1", "full"))

        // A deleted account leaves nothing, and the directory can be written again.
        again.forgetAll()
        assertNull(again.get("g2", "o1", "full"))
        again.put("g3", "o1", "full", byteArrayOf(11))
        assertArrayEquals(byteArrayOf(11), again.get("g3", "o1", "full"))
    }

    @Test
    fun aNameIsNeverAPath() {
        val root = Files.createTempDirectory("kept").resolve("files").toFile()
        val files = DirectoryFiles(root)
        files.put("../outside", "../../o", "full/../x", byteArrayOf(1))
        assertArrayEquals(byteArrayOf(1), files.get("../outside", "../../o", "full/../x"))
        // Everything written is under the root.
        val written = root.walkTopDown().filter { it.isFile }.toList()
        assertTrue(written.toString(), written.size == 1 && written.single().canonicalPath.startsWith(root.canonicalPath + "/"))
        assertTrue(root.parentFile.listFiles()!!.all { it == root })
    }
}
