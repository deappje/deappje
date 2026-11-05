package com.deappje.android.shell

import com.deappje.android.model.Preferences
import java.io.File
import java.util.Properties

/**
 * The shell's own preferences (the upload quality, per device and per
 * group) as one properties file beside the store. Nothing here is secret
 * and nothing here is the core's: the core's state goes through its
 * `Storage` and `Secrets` seams.
 */
class FilePreferences(private val file: File) : Preferences {
    private val values = Properties().apply {
        if (file.isFile) file.inputStream().use { load(it) }
    }

    @Synchronized override fun get(key: String): String? = values.getProperty(key)

    @Synchronized override fun keys(prefix: String): List<String> = values.stringPropertyNames().filter { it.startsWith(prefix) }.sorted()

    @Synchronized override fun set(key: String, value: String?) {
        if (value == null) values.remove(key) else values.setProperty(key, value)
        file.parentFile?.mkdirs()
        val next = File(file.parentFile, file.name + ".next")
        next.outputStream().use { values.store(it, null) }
        if (!next.renameTo(file)) {
            file.delete()
            check(next.renameTo(file)) { "the preferences could not be written" }
        }
    }
}
