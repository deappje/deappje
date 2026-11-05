package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.ObjectView
import uniffi.deappje_core.Uuid

/**
 * The sections of a group, in the one order every shell shows them
 * (docs/01-deappje/07-shells.md, "Screen map"): on a phone a scrolling bar
 * under the group's title.
 */
enum class Section(val title: String) {
    Timeline("Timeline"),
    Chat("Chat"),
    Photos("Photos"),
    Lists("Lists"),
    Notes("Notes"),
    Calendar("Calendar"),
    Polls("Polls"),
    Money("Money"),
    Places("Places"),
}

/** The open group as its screen shows it, read from what the phone holds. */
data class GroupState(
    val id: Uuid,
    /** The profile's name, once this device can read it. */
    val name: String? = null,
    /** The caller's role: `admin`, `member` or `viewer`. */
    val role: String = "",
    val section: Section = Section.Timeline,
    val timeline: List<PostRow> = emptyList(),
    val chat: List<MessageRow> = emptyList(),
    val albums: List<AlbumRow> = emptyList(),
    val lists: List<TodoListRow> = emptyList(),
    val notes: List<NoteRow> = emptyList(),
    val days: List<DayRow> = emptyList(),
    val polls: List<PollRow> = emptyList(),
    val pools: List<PoolRow> = emptyList(),
    val places: List<PlaceGroup> = emptyList(),
    /** The invite link last made, as it is shared. */
    val inviteLink: String? = null,
    /** What a photo is resized to before it is uploaded into this group from this phone; null follows the phone's default. */
    val uploadQuality: UploadQuality? = null,
) {
    /** A viewer reads only (the core refuses its writes): the screens offer it none. */
    val canWrite: Boolean get() = role != "viewer"
}

/**
 * The objects of a group as the sections read them: by id, by parent, the
 * reader, and the names the members gave themselves.
 */
internal class Held(val objects: List<ObjectView>, val me: Uuid?) {
    private val byParent: Map<Uuid?, List<ObjectView>> = objects.groupBy { it.parentId }
    private val byId: Map<Uuid, ObjectView> = objects.associateBy { it.id }

    /** Each member's display name, from the profile only that member writes. */
    val names: Map<Uuid, String> = objects
        .mapNotNull { o -> (o.body as? ObjectBody.MemberProfile)?.v1?.displayName?.takeIf { it.isNotBlank() }?.let { o.author to it } }
        .toMap()

    fun under(parent: Uuid): List<ObjectView> = byParent[parent].orEmpty()

    operator fun get(id: Uuid): ObjectView? = byId[id]

    fun own(o: ObjectView): Boolean = me != null && o.author == me

    /** A member as the screens name them: the name they chose, or the start of their id until they choose one. */
    fun name(user: Uuid): String = names[user] ?: user.take(8)
}

/** Re-reads the open group from the store; no server is asked. */
internal suspend fun AppModel.reloadGroup() {
    val id = mutable.value.group?.id ?: return
    val held = Held(core.listObjects(id), mutable.value.userId)
    val profile = held[core.groupProfileId(id)]?.body as? ObjectBody.GroupProfile
    val general = core.generalPoolId(id)
    mutable.update { s ->
        val group = s.group?.takeIf { it.id == id } ?: return@update s
        val row = s.groups.firstOrNull { it.view.id == id }
        s.copy(
            group = group.copy(
                name = profile?.v1?.name?.takeIf { it.isNotBlank() } ?: row?.name,
                role = row?.view?.role ?: group.role,
                timeline = timeline(held),
                chat = chat(held),
                albums = albums(held),
                lists = todoLists(held),
                notes = notes(held),
                days = days(held, zone),
                polls = polls(held),
                pools = pools(held, general),
                places = places(held),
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

/** Changes what of the open group is on the screen. */
internal fun AppModel.inGroup(change: (GroupState) -> GroupState) = mutable.update { s -> s.copy(group = s.group?.let(change)) }

/** Shows one section's list. */
fun AppModel.showSection(section: Section) = inGroup { it.copy(section = section) }

/** An invite link for the open group, shown until dismissed. */
suspend fun AppModel.invite() = act {
    val id = mutable.value.group?.id ?: return@act
    val link = core.createInvite(id, "member", 0L, 0)
    refreshNow()
    inGroup { if (it.id == id) it.copy(inviteLink = origin + link) else it }
}

fun AppModel.dismissInvite() = inGroup { it.copy(inviteLink = null) }
