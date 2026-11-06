package com.deappje.android

import com.deappje.android.shell.DirectoryFiles
import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The files a phone keeps as they are: there after a reopen, replaced whole, gone with their group and with the account. */
class DirectoryFilesTest {
    @Test
    fun aReopenedDirectoryHoldsWhatWasKept() {
        val root = Files.createTempDirectory("kept").resolve("nested/files").toFile()
        val first = DirectoryFiles(root)
        assertNull(first.get("g1", "o1", "full", "aa"))
        first.put("g1", "o1", "full", "aa", byteArrayOf(1, 2, 3))
        first.put("g1", "o2", "file", "bb", byteArrayOf(4))
        first.put("g2", "o1", "full", "cc", byteArrayOf(5, 6))

        val again = DirectoryFiles(root)
        assertArrayEquals(byteArrayOf(1, 2, 3), again.get("g1", "o1", "full", "aa"))
        assertArrayEquals(byteArrayOf(4), again.get("g1", "o2", "file", "bb"))
        assertArrayEquals(byteArrayOf(5, 6), again.get("g2", "o1", "full", "cc"))
        assertNull(again.get("g1", "o1", "file", "aa"))

        // A slot holds one version: a replaced file is not answered for the new one, and the old one is not kept beside it.
        assertNull(again.get("g1", "o1", "full", "dd"))
        again.put("g1", "o1", "full", "dd", byteArrayOf(7, 8, 9, 10))
        assertArrayEquals(byteArrayOf(7, 8, 9, 10), again.get("g1", "o1", "full", "dd"))
        assertNull(again.get("g1", "o1", "full", "aa"))
        assertEquals(3, root.walkTopDown().count { it.isFile })

        // A group that is left or forgotten takes its files along, and only its own.
        again.forget("g1")
        assertNull(again.get("g1", "o1", "full", "dd"))
        assertNull(again.get("g1", "o2", "file", "bb"))
        assertArrayEquals(byteArrayOf(5, 6), DirectoryFiles(root).get("g2", "o1", "full", "cc"))

        // A deleted account leaves nothing, and the directory can be written again.
        again.forgetAll()
        assertNull(again.get("g2", "o1", "full", "cc"))
        again.put("g3", "o1", "full", "ee", byteArrayOf(11))
        assertArrayEquals(byteArrayOf(11), again.get("g3", "o1", "full", "ee"))
    }

    @Test
    fun aNameIsNeverAPath() {
        val root = Files.createTempDirectory("kept").resolve("files").toFile()
        val files = DirectoryFiles(root)
        files.put("../outside", "../../o", "full/../x", "../v", byteArrayOf(1))
        assertArrayEquals(byteArrayOf(1), files.get("../outside", "../../o", "full/../x", "../v"))
        // Everything written is under the root.
        val written = root.walkTopDown().filter { it.isFile }.toList()
        assertTrue(written.toString(), written.size == 1 && written.single().canonicalPath.startsWith(root.canonicalPath + "/"))
        assertTrue(root.parentFile.listFiles()!!.all { it == root })
    }
}
