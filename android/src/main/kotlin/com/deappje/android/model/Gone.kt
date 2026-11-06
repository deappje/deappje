package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.SyncReport
import uniffi.deappje_core.Uuid

/**
 * A group that is not the person's any more, and that this phone still
 * holds: the server said it is gone, and a server's word deletes nothing
 * on a device (core/AGENTS.md, `groups_gone`). It stays, and can be
 * exported, until the person forgets it.
 */
data class GoneRow(
    val groupId: Uuid,
    /** The group's name as this phone last knew it. */
    val name: String?,
    /** Whether the group was deleted for everyone; otherwise the person was removed from it, or left it on another device. */
    val deleted: Boolean,
)

private const val GONE = "gone/"

/** The gone groups this phone remembers: the sync tells of each once, so the shell keeps the list. */
internal fun AppModel.goneGroups(): List<GoneRow> = preferences.keys(GONE).mapNotNull { key ->
    val (kind, name) = preferences.get(key)?.split('|', limit = 2)?.let { it[0] to it.getOrNull(1) } ?: return@mapNotNull null
    GoneRow(key.removePrefix(GONE), name?.takeIf { it.isNotEmpty() }, kind == "deleted")
}

/** Takes note of what a sync says is gone, with the names the list still had, and of what it swept; says both to the person. */
internal fun AppModel.noteGone(report: SyncReport) {
    val names = mutable.value.groups.associate { it.view.id to it.name }
    for (gone in report.groupsGone) {
        preferences.set(GONE + gone.groupId, (if (gone.deleted) "deleted" else "removed") + "|" + names[gone.groupId].orEmpty())
    }
    if (report.groupsGone.isNotEmpty()) {
        mutable.update { it.copy(gone = goneGroups()) }
        notice(
            report.groupsGone.joinToString(" ") { gone ->
                val name = names[gone.groupId] ?: "A group"
                if (gone.deleted) "$name was deleted." else "You are no longer a member of $name."
            } + " What this phone holds of it stays until you forget it, from the groups list.",
        )
    }
    if (report.retentionSwept.isNotEmpty()) {
        notice(
            report.retentionSwept.joinToString(" ") { swept ->
                val name = names[swept.groupId] ?: "a group"
                val count = swept.messages.toInt()
                "${if (count == 1) "One message" else "$count messages"} in $name ${if (count == 1) "was" else "were"} older than the group keeps its chat and ${if (count == 1) "is" else "are"} gone."
            },
        )
    }
}

/**
 * Forgets a group that is gone: this phone's rows and keys of it are
 * removed, and its calendar. The core refuses a group that is still the
 * person's.
 */
suspend fun AppModel.forgetGroup(groupId: Uuid) = act {
    core.forgetGroup(groupId)
    preferences.set(GONE + groupId, null)
    unmirror(groupId)
    files.forget(groupId)
    mutable.update { it.copy(gone = goneGroups()) }
}
