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
    /** The members as the server lists them, with the names they gave themselves. */
    val members: List<MemberRow> = emptyList(),
    /** The album whose photos are shown, if one is open. */
    val openAlbum: Uuid? = null,
    /** The photo shown full size, if one is open, wherever it hangs. */
    val openPhoto: Uuid? = null,
    /** The open photo's file, once it is downloaded and decrypted. */
    val photoFull: ByteArray? = null,
    /** The todo list whose items are shown, if one is open. */
    val openList: Uuid? = null,
    /** The note in the editor, if one is open. */
    val note: NoteDetail? = null,
    /** The pool whose expenses and settlements are shown, if one is open. */
    val openPool: Uuid? = null,
    /** A file fetched for the person to look at (a ticket), until the screen has handed it to a viewer. */
    val openFile: OpenFile? = null,
) {
    /** A viewer reads only (the core refuses its writes): the screens offer it none. */
    val canWrite: Boolean get() = role != "viewer"

    val album: AlbumRow? get() = albums.firstOrNull { it.id == openAlbum }

    val list: TodoListRow? get() = lists.firstOrNull { it.id == openList }

    val pool: PoolRow? get() = pools.firstOrNull { it.id == openPool }

    /** The open photo, found wherever photos hang: in an album, under a post, on a message. */
    val photo: PhotoRow?
        get() = openPhoto?.let { id ->
            (albums.asSequence().flatMap { it.photos } + timeline.asSequence().flatMap { it.photos } + chat.asSequence().flatMap { it.photos })
                .firstOrNull { it.id == id }
        }
}

/** A decrypted file on its way to a viewer: whose it is and its bytes. */
class OpenFile(val objectId: Uuid, val bytes: ByteArray)

/** A member of the group. */
data class MemberRow(
    val userId: Uuid,
    /** `admin`, `member` or `viewer`. */
    val role: String,
    val joinedAtMs: Long,
    /** The name the member gave themselves, or the start of their id until they do. */
    val name: String,
    /** Whether this is the reader. */
    val me: Boolean,
)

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
    val note = reloadNote(id, held)
    val nowMs = now()
    mutable.update { s ->
        val group = s.group?.takeIf { it.id == id } ?: return@update s
        val row = s.groups.firstOrNull { it.view.id == id }
        val next = group.copy(
            name = profile?.v1?.name?.takeIf { it.isNotBlank() } ?: row?.name,
            role = row?.view?.role ?: group.role,
            members = group.members.map { it.copy(name = held.name(it.userId)) },
            timeline = timeline(held),
            chat = chat(held),
            albums = albums(held),
            lists = todoLists(held),
            notes = notes(held),
            days = days(held, zone),
            polls = polls(held, nowMs),
            pools = pools(held, general),
            places = places(held),
            note = note,
        )
        // What was open and is gone (deleted here or elsewhere) closes.
        val photoGone = next.openPhoto != null && next.photo == null
        s.copy(
            group = next.copy(
                openAlbum = next.openAlbum?.takeIf { next.album != null },
                openList = next.openList?.takeIf { next.list != null },
                openPool = next.openPool?.takeIf { next.pool != null },
                openPhoto = next.openPhoto?.takeIf { !photoGone },
                photoFull = next.photoFull?.takeIf { !photoGone },
            ),
        )
    }
}

/** The members as the server lists them; kept as they were while it cannot be reached. */
internal suspend fun AppModel.reloadMembers() {
    val id = mutable.value.group?.id ?: return
    val me = mutable.value.userId
    val members = core.listMembers(id)
    inGroup { g -> if (g.id == id) g.copy(members = members.map { MemberRow(it.userId, it.role, it.joinedAtMs, it.userId.take(8), it.userId == me) }) else g }
}

/**
 * One step back inside a group: what is open closes (a photo, the note in
 * the editor with what was written kept, an album, a list), and from the
 * sections the way is back to the groups.
 */
suspend fun AppModel.back() {
    val group = mutable.value.group
    when {
        group == null -> open(Screen.Groups)
        group.openPhoto != null -> openPhoto(null)
        group.note != null -> closeNote()
        group.openAlbum != null -> openAlbum(null)
        group.openList != null -> openList(null)
        group.openPool != null -> openPool(null)
        else -> open(Screen.Groups)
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
