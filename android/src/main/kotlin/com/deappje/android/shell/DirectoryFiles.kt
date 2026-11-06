package com.deappje.android.shell

import com.deappje.android.model.KeptFiles
import java.io.File

/**
 * The files this phone keeps as they are (model/Files.kt): one file per
 * group, object and slot under a directory beside the store, written
 * through a rename. Not a cache the system may empty: a file this phone
 * attached is the copy that brings it back once the bucket's four weeks
 * are over.
 */
class DirectoryFiles(private val root: File) : KeptFiles {
    private fun file(groupId: String, objectId: String, slot: String) = File(File(File(root, safe(groupId)), safe(objectId)), safe(slot))

    /** Ids and slots are plain already; anything else never becomes a path. */
    private fun safe(part: String) = part.replace(Regex("[^A-Za-z0-9_-]"), "_")

    @Synchronized override fun get(groupId: String, objectId: String, slot: String): ByteArray? =
        file(groupId, objectId, slot).takeIf { it.isFile }?.readBytes()

    @Synchronized override fun put(groupId: String, objectId: String, slot: String, bytes: ByteArray) {
        val target = file(groupId, objectId, slot)
        target.parentFile?.mkdirs()
        val next = File(target.parentFile, target.name + ".next")
        next.writeBytes(bytes)
        if (!next.renameTo(target)) {
            target.delete()
            check(next.renameTo(target)) { "a kept file could not be written" }
        }
    }

    @Synchronized override fun forget(groupId: String) {
        File(root, safe(groupId)).deleteRecursively()
    }

    @Synchronized override fun forgetAll() {
        root.deleteRecursively()
    }
}
