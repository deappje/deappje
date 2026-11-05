package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.ObjectView
import uniffi.deappje_core.Uuid

/** The open group as its screen shows it, read from what the phone holds. */
data class GroupState(
    val id: Uuid,
    /** The profile's name, once this device can read it. */
    val name: String? = null,
    /** The caller's role: `admin`, `member` or `viewer`. */
    val role: String = "",
    val posts: List<PostRow> = emptyList(),
    /** The invite link last made, as it is shared. */
    val inviteLink: String? = null,
) {
    /** A viewer reads only (the core refuses its writes): the screens offer it none. */
    val canWrite: Boolean get() = role != "viewer"
}

/** The objects of a group as the sections read them: by parent, and the reader. */
internal class Held(val objects: List<ObjectView>, val me: Uuid?) {
    private val byParent: Map<Uuid?, List<ObjectView>> = objects.groupBy { it.parentId }

    fun under(parent: Uuid): List<ObjectView> = byParent[parent].orEmpty()

    fun own(o: ObjectView): Boolean = me != null && o.author == me
}

/** Re-reads the open group from the store; no server is asked. */
internal suspend fun AppModel.reloadGroup() {
    val id = mutable.value.group?.id ?: return
    val held = Held(core.listObjects(id), mutable.value.userId)
    val profile = held.objects.firstNotNullOfOrNull { it.body as? ObjectBody.GroupProfile }?.v1
    mutable.update { s ->
        val group = s.group?.takeIf { it.id == id } ?: return@update s
        val row = s.groups.firstOrNull { it.view.id == id }
        s.copy(
            group = group.copy(
                name = profile?.name?.takeIf { it.isNotBlank() } ?: row?.name,
                role = row?.view?.role ?: group.role,
                posts = posts(held),
            ),
        )
    }
}

/** One write in the open group: made, synced, and the screen re-read. */
internal suspend fun AppModel.write(block: suspend (groupId: Uuid) -> Unit) = act {
    val id = mutable.value.group?.id ?: return@act
    block(id)
    refreshNow()
}

/** An invite link for the open group, shown until dismissed. */
suspend fun AppModel.invite() = act {
    val id = mutable.value.group?.id ?: return@act
    val link = core.createInvite(id, "member", 0L, 0)
    refreshNow()
    mutable.update { s -> s.copy(group = s.group?.takeIf { it.id == id }?.copy(inviteLink = origin + link)) }
}

fun AppModel.dismissInvite() = mutable.update { s -> s.copy(group = s.group?.copy(inviteLink = null)) }
