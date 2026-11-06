package com.deappje.android.shell

import com.deappje.android.model.KeptFiles
import java.io.File

/**
 * The files this phone keeps as they are (model/Files.kt): one file per
 * group, object and slot under a directory beside the store, named by the
 * version it is (the reference's hash), written through a rename. A slot
 * holds one version: keeping another removes the one before. Not a cache
 * the system may empty: a file this phone attached is the copy that
 * brings it back once the bucket's four weeks are over.
 */
class DirectoryFiles(private val root: File) : KeptFiles {
    private fun slotDir(groupId: String, objectId: String, slot: String) = File(File(File(root, safe(groupId)), safe(objectId)), safe(slot))

    /** Ids, slots and hashes are plain already; anything else never becomes a path. */
    private fun safe(part: String) = part.replace(Regex("[^A-Za-z0-9_-]"), "_").ifEmpty { "_" }

    @Synchronized override fun get(groupId: String, objectId: String, slot: String, version: String): ByteArray? =
        File(slotDir(groupId, objectId, slot), safe(version)).takeIf { it.isFile }?.readBytes()

    @Synchronized override fun put(groupId: String, objectId: String, slot: String, version: String, bytes: ByteArray) {
        val dir = slotDir(groupId, objectId, slot)
        check(dir.isDirectory || dir.mkdirs()) { "a kept file could not be written" }
        val target = File(dir, safe(version))
        val next = File(dir, ".next")
        next.writeBytes(bytes)
        if (!next.renameTo(target)) {
            target.delete()
            check(next.renameTo(target)) { "a kept file could not be written" }
        }
        dir.listFiles()?.filter { it != target }?.forEach { it.delete() }
    }

    @Synchronized override fun forget(groupId: String) {
        File(root, safe(groupId)).deleteRecursively()
    }

    @Synchronized override fun forgetAll() {
        root.deleteRecursively()
    }
}
