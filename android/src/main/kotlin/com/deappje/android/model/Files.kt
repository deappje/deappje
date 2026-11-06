package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.FileRef
import uniffi.deappje_core.SyncReport
import uniffi.deappje_core.Uuid

/** A file a person picked: its bytes, and what the platform says it is called and what kind it is. */
class Picked(val bytes: ByteArray, val name: String = "", val mediaType: String = "")

/**
 * The files this phone keeps as they are: what it attached itself and
 * what it fetched to show. The bucket keeps a file four weeks; after that
 * a member's phone that still has the bytes is who brings it back
 * (`Core.supplyFile`), and this is where they are. A directory beside the
 * store on a phone, memory in a test.
 */
interface KeptFiles {
    /** The bytes kept for a slot, when they are the file [version] names; a slot whose file was replaced since answers nothing. */
    fun get(groupId: Uuid, objectId: Uuid, slot: String, version: String): ByteArray?

    /** Keeps a slot's file, in place of whatever was kept for the slot before. */
    fun put(groupId: Uuid, objectId: Uuid, slot: String, version: String, bytes: ByteArray)

    /** Forgets every file of a group: it was left, forgotten or deleted. */
    fun forget(groupId: Uuid)

    /** Forgets everything: the account is deleted. */
    fun forgetAll()
}

class MemoryFiles : KeptFiles {
    private val files = HashMap<String, Pair<String, ByteArray>>()

    @Synchronized override fun get(groupId: Uuid, objectId: Uuid, slot: String, version: String): ByteArray? =
        files["$groupId/$objectId/$slot"]?.takeIf { it.first == version }?.second

    @Synchronized override fun put(groupId: Uuid, objectId: Uuid, slot: String, version: String, bytes: ByteArray) {
        files["$groupId/$objectId/$slot"] = version to bytes
    }

    @Synchronized override fun forget(groupId: Uuid) {
        files.keys.removeAll { it.startsWith("$groupId/") }
    }

    @Synchronized override fun forgetAll() = files.clear()
}

/**
 * A file's name as its reference carries it (`FileRef.name`): the last
 * part of what the platform called it, never a path, and with [extension]
 * in place of its own when the bytes were re-encoded.
 */
internal fun fileName(picked: String, fallback: String, extension: String? = null): String {
    val last = picked.substringAfterLast('/').substringAfterLast('\\').trim().ifEmpty { fallback }
    return if (extension == null) last else last.substringBeforeLast('.', last).ifEmpty { fallback.substringBeforeLast('.') } + "." + extension
}

/** Which file a reference names, for the phone's kept copy: the hash of what was uploaded, so a slot's replaced file is never shown for the new one. */
internal val FileRef.version: String get() = sha256.joinToString("") { "%02x".format(it) }

/** A media type as a reference carries it: printable ASCII, or nothing. */
internal fun mediaType(picked: String): String = picked.trim().takeIf { type -> type.isNotEmpty() && type.all { it.code in 0x21..0x7e } }.orEmpty()

/**
 * Attaches a file to an object's slot: the core seals it and keeps it for
 * the next sync, which uploads it before the object that names it
 * (`Core.attachFile`), so this needs no network. The reference answered
 * gets the file's name and kind before it goes into the object, and the
 * bytes are kept on this phone.
 */
internal suspend fun AppModel.attachTo(groupId: Uuid, objectId: Uuid, slot: String, bytes: ByteArray, name: String, mediaType: String): FileRef {
    val reference = core.attachFile(groupId, objectId, slot, bytes).copy(name = name, mediaType = mediaType)
    files.put(groupId, objectId, slot, reference.version, bytes)
    return reference
}

/**
 * A file's bytes for showing: from this phone when it kept them, else
 * downloaded and decrypted by the core and kept from then on. Null when
 * the server cannot be reached (the offline state) or the bucket no longer
 * has the file; then a member who has it is asked to bring it back
 * (`Core.requestFile`) and the person is told.
 */
internal suspend fun AppModel.fetch(groupId: Uuid, objectId: Uuid, file: FileRef): ByteArray? {
    files.get(groupId, objectId, file.slot, file.version)?.let { return it }
    var bytes: ByteArray? = null
    try {
        reaching { bytes = core.downloadFile(groupId, objectId, file) }
    } catch (e: CoreException.Api) {
        if (e.code != "not_found") throw e
        // The bucket keeps a file four weeks. Whoever still has it on their phone can bring it back.
        val asked = try {
            core.requestFile(groupId, objectId)
        } catch (_: CoreException) {
            false
        }
        notice(
            if (asked) {
                "This file is no longer on the server. A member whose phone still has it was asked to bring it back; it shows here when one has."
            } else {
                "This file is no longer on the server, and no other phone holds this group to bring it back."
            },
        )
    }
    bytes?.let { files.put(groupId, objectId, file.slot, file.version, it) }
    return bytes
}

/**
 * What a sync asks of the shell about files (core/AGENTS.md, "Wake-ups"):
 * a file another phone wants and this one still has is supplied; a file
 * this phone asked for and that is back is fetched again if it is the one
 * on the screen, and one nobody brought back is said to be gone.
 */
internal suspend fun AppModel.answerFiles(report: SyncReport) {
    for (wanted in report.filesWanted) {
        val bytes = files.get(wanted.groupId, wanted.objectId, wanted.file.slot, wanted.file.version) ?: continue
        try {
            reaching { core.supplyFile(wanted.groupId, wanted.objectId, bytes) }
        } catch (e: CoreException) {
            // Someone else was first, or the group is no longer this phone's to write to.
            log("a file wanted was not supplied: ${AppModel.describe(e)}")
        }
    }
    for (answer in report.filesAnswered) {
        val open = mutable.value.group?.takeIf { it.id == answer.groupId }
        if (!answer.restored) {
            notice("Nobody whose phone still has that file answered in time: it is gone.")
        } else if (open?.openPhoto == answer.objectId) {
            val file = open.photo?.full ?: continue
            val bytes = fetch(answer.groupId, answer.objectId, file)
            inGroup { if (it.openPhoto == answer.objectId) it.copy(photoFull = bytes) else it }
        } else {
            notice("A file you asked for is back on the server.")
        }
    }
}
