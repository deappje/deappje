package com.deappje.android

import com.deappje.android.shell.FilePreferences
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The shell's own preferences file: what is set is there after a reopen, what is forgotten is gone. */
class FilePreferencesTest {
    @Test
    fun aReopenedFileHoldsWhatWasSet() {
        val file = Files.createTempDirectory("prefs").resolve("nested/preferences").toFile()
        val first = FilePreferences(file)
        assertNull(first.get("upload_quality"))
        first.set("upload_quality", "High")
        first.set("upload_quality/g1", "Small")
        first.set("upload_quality/g2", "Original")
        first.set("upload_quality/g2", null)
        assertEquals("High", first.get("upload_quality"))

        val again = FilePreferences(file)
        assertEquals("High", again.get("upload_quality"))
        assertEquals("Small", again.get("upload_quality/g1"))
        assertNull(again.get("upload_quality/g2"))
    }
}
