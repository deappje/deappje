package com.deappje.android.model

import java.time.YearMonth
import kotlinx.coroutines.flow.update
import uniffi.deappje_core.GroupKind
import uniffi.deappje_core.GroupSection
import uniffi.deappje_core.MemberProfile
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

    /** The recommendations as a list today; the map itself and live positions come with docs/01-deappje/08-map.md. */
    Map("Map"),
    ;

    /** The section as the core's unread counts name it. */
    internal val counted: GroupSection
        get() = when (this) {
            Timeline -> GroupSection.TIMELINE
            Chat -> GroupSection.CHAT
            Photos -> GroupSection.PHOTOS
            Lists -> GroupSection.LISTS
            Notes -> GroupSection.NOTES
            Calendar -> GroupSection.CALENDAR
            Polls -> GroupSection.POLLS
            Money -> GroupSection.MONEY
            Map -> GroupSection.PLACES
        }
}

/** What of a group is on the screen: its sections, or one of the pages beside them. */
enum class GroupPage { Sections, Members, Invite, Settings }

/** The open group as its screen shows it, read from what the phone holds. */
data class GroupState(
    val id: Uuid,
    /** The profile's name, once this device can read it. */
    val name: String? = null,
    /** The caller's role: `admin`, `member` or `viewer`. */
    val role: String = "",
    val page: GroupPage = GroupPage.Sections,
    val section: Section = Section.Timeline,
    /** The timeline as the core projects it: posts and the other sections' activity, newest first. */
    val timeline: List<TimelineRow> = emptyList(),
    /** How many of the core's entries the timeline shows; "show earlier" raises it. */
    val timelineLimit: Int = TIMELINE_PAGE,
    val chat: List<MessageRow> = emptyList(),
    val albums: List<AlbumRow> = emptyList(),
    val lists: List<TodoListRow> = emptyList(),
    val notes: List<NoteRow> = emptyList(),
    /** The month of the calendar that is shown. */
    val month: YearMonth = YearMonth.of(1970, 1),
    /** That month's entries as the core derives them, under the day each starts on. */
    val days: List<DayRow> = emptyList(),
    /** The event in the form, when the form is open. */
    val editingEvent: EventEdit? = null,
    /** Whether the group's calendar is mirrored into this phone's own. */
    val mirror: Boolean = false,
    val polls: List<PollRow> = emptyList(),
    val pools: List<PoolRow> = emptyList(),
    val places: List<PlaceGroup> = emptyList(),
    /** The invite last made on this phone: its link and the link's QR. */
    val invite: InviteState? = null,
    /** The group's profile as the settings page edits it. */
    val settings: GroupSettings? = null,
    /** The group this is a subgroup of, if it is one. */
    val parentGroupId: Uuid? = null,
    /** What a photo is resized to before it is uploaded into this group from this phone; null follows the phone's default. */
    val uploadQuality: UploadQuality? = null,
    /** The members as the server lists them, with the names they gave themselves. */
    val members: List<MemberRow> = emptyList(),
    /** The devices that hold the group's keys, as the server lists them. */
    val devices: List<DeviceRow> = emptyList(),
    /** For a subgroup: the parent's members who are not in it yet, whom an admin can add. */
    val addable: List<MemberRow> = emptyList(),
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
    /** What is new in each section since this phone last showed it, as the core counts it; a section with nothing new is not in it. */
    val unread: kotlin.collections.Map<Section, Int> = emptyMap(),
    /** The subgroups of this group that are side chats: listed in its chat (06-object-types.md, `group_profile.kind`). */
    val sideChats: List<SideChat> = emptyList(),
) {
    /** A viewer reads only (the core refuses its writes): the screens offer it none. */
    val canWrite: Boolean get() = role != "viewer"

    /** What this group offers: every section, or for a subgroup that is a side chat, its chat alone. */
    val sections: List<Section> get() = if (settings?.kind == GroupKind.CHAT && parentGroupId != null) listOf(Section.Chat) else Section.entries

    /** The timeline's posts alone. */
    val posts: List<PostRow> get() = timeline.filterIsInstance<PostRow>()

    /** Whether the core may have more entries than the timeline shows. */
    val timelineHasMore: Boolean get() = timeline.size >= timelineLimit

    /** An admin changes roles and removes members; the server refuses anyone else. */
    val isAdmin: Boolean get() = role == "admin"

    /** An invite is an admin's to make (07-shells.md, "What every shell writes the same"). */
    val canInvite: Boolean get() = isAdmin

    val album: AlbumRow? get() = albums.firstOrNull { it.id == openAlbum }

    val list: TodoListRow? get() = lists.firstOrNull { it.id == openList }

    val pool: PoolRow? get() = pools.firstOrNull { it.id == openPool }

    /** The open photo, found wherever photos hang: in an album, under a post, on a message. */
    val photo: PhotoRow?
        get() = openPhoto?.let { id ->
            (albums.asSequence().flatMap { it.photos } + posts.asSequence().flatMap { it.photos } + chat.asSequence().flatMap { it.photos })
                .firstOrNull { it.id == id }
        }
}

/** A subgroup that is a side chat, as its parent's chat lists it. */
data class SideChat(val id: Uuid, val name: String?, val waiting: Boolean)

/** A decrypted file on its way to a viewer: whose it is, its bytes, and the name and kind its reference gives it (empty on an older one). */
class OpenFile(val objectId: Uuid, val bytes: ByteArray, val name: String = "", val mediaType: String = "")

/** Who is who in a group: each member's profile, the one object only that member writes. */
internal class People(profiles: List<ObjectView>) {
    val profiles: Map<Uuid, MemberProfile> = profiles.mapNotNull { o -> (o.body as? ObjectBody.MemberProfile)?.v1?.let { o.author to it } }.toMap()

    /** Each member's display name, as they gave it. */
    val names: Map<Uuid, String> = this.profiles.mapValues { it.value.displayName }.filterValues { it.isNotBlank() }

    /** A member as the screens name them: the name they chose, or the start of their id until they choose one. */
    fun name(user: Uuid): String = names[user] ?: user.take(8)
}

/**
 * The objects a section reads, by id and by parent, with the reader and
 * who is who. Only the types the section shows are in it: they are asked
 * for by type (`Core.listObjectsOf`), so no other row is opened.
 */
internal class Held(val objects: List<ObjectView>, val me: Uuid?, val canWrite: Boolean = true, val people: People = People(emptyList())) {
    private val byParent: Map<Uuid?, List<ObjectView>> = objects.groupBy { it.parentId }
    private val byId: Map<Uuid, ObjectView> = objects.associateBy { it.id }

    fun under(parent: Uuid): List<ObjectView> = byParent[parent].orEmpty()

    operator fun get(id: Uuid): ObjectView? = byId[id]

    fun own(o: ObjectView): Boolean = me != null && o.author == me

    /** Edit and delete are offered on one's own only, and to a viewer never. */
    fun editable(o: ObjectView): Boolean = canWrite && own(o)

    fun name(user: Uuid): String = people.name(user)
}

/** The types each section reads, as `Core.listObjectsOf` names them. */
internal val Section.types: List<String>
    get() = when (this) {
        Section.Timeline -> listOf("Post", "Photo", "Comment", "Reaction")
        Section.Chat -> listOf("Message", "Photo")
        Section.Photos -> listOf("Album", "Photo", "Comment", "Reaction")
        Section.Lists -> listOf("TodoList", "TodoItem")
        Section.Notes -> listOf("Note")
        Section.Calendar -> listOf("Event")
        Section.Polls -> listOf("Poll")
        Section.Money -> listOf("ExpensePool", "Expense", "Settlement", "TicketShare")
        Section.Map -> listOf("Venue", "Comment", "Reaction")
    }

/**
 * Re-reads the open group from the store; no server is asked. Only what
 * is on the screen is read: who is who and the group's profile, and the
 * section that is shown, each by its types. A section not shown keeps the
 * rows it had until it is shown again.
 */
internal suspend fun AppModel.reloadGroup() {
    val open = mutable.value.group ?: return reloadUnread()
    val id = open.id
    val role = mutable.value.groups.firstOrNull { it.view.id == id }?.view?.role ?: open.role
    val about = core.listObjectsOf(id, listOf("GroupProfile", "MemberProfile"), null)
    val people = People(about)
    val profile = about.firstNotNullOfOrNull { it.body as? ObjectBody.GroupProfile }
    val held = if (open.page == GroupPage.Sections) Held(core.listObjectsOf(id, open.section.types, null), mutable.value.userId, role != "viewer", people) else null
    // The members' positions are on the members page until the map: read when it is shown.
    val positions = if (open.page == GroupPage.Members) core.liveLocations(id).associate { it.userId to it.row() } else null
    val shown: (GroupState) -> GroupState = when {
        held == null -> { g -> g }
        else -> when (open.section) {
            Section.Timeline -> timeline(id, held, open.timelineLimit).let { rows -> { g -> g.copy(timeline = rows) } }
            Section.Chat -> chat(held).let { rows -> { g -> g.copy(chat = rows) } }
            Section.Photos -> albums(held).let { rows -> { g -> g.copy(albums = rows) } }
            Section.Lists -> todoLists(held).let { rows -> { g -> g.copy(lists = rows) } }
            Section.Notes -> notes(held).let { rows -> { g -> g.copy(notes = rows) } }
            Section.Calendar -> calendarDays(id, open.month, held).let { rows -> { g -> g.copy(days = rows) } }
            Section.Polls -> polls(id, held).let { rows -> { g -> g.copy(polls = rows) } }
            Section.Money -> pools(id, held).let { rows -> { g -> g.copy(pools = rows) } }
            Section.Map -> places(held).let { rows -> { g -> g.copy(places = rows) } }
        }
    }
    val note = reloadNote(id)
    mutable.update { s ->
        val group = s.group?.takeIf { it.id == id } ?: return@update s
        val row = s.groups.firstOrNull { it.view.id == id }
        val sideChats = s.groups
            .filter { it.view.parentGroupId == id && it.kind == GroupKind.CHAT }
            .map { SideChat(it.view.id, it.name, it.waiting) }
        val next = shown(
            group.copy(
                sideChats = sideChats,
                name = profile?.v1?.name?.takeIf { it.isNotBlank() } ?: row?.name,
                role = row?.view?.role ?: group.role,
                parentGroupId = row?.view?.parentGroupId ?: group.parentGroupId,
                settings = profile?.v1?.let { GroupSettings(it.name, it.description, it.avatar, it.messageRetentionMonths?.toInt() ?: DEFAULT_RETENTION_MONTHS, it.kind) },
                members = group.members.map { m -> m.with(people, if (positions != null) positions[m.userId] else m.position) },
                devices = group.devices.map { it.copy(userName = people.name(it.userId)) },
                mirror = mirrored(id),
                note = note,
            ),
        )
        // What was open and is gone (deleted here or elsewhere) closes; a side chat has its chat and nothing else.
        // (The unread counts follow below, once the section on the screen is marked seen.)
        val photoGone = held != null && next.openPhoto != null && next.photo == null
        s.copy(
            group = next.copy(
                section = next.section.takeIf { it in next.sections } ?: next.sections.first(),
                openAlbum = next.openAlbum?.takeIf { next.section != Section.Photos || held == null || next.album != null },
                openList = next.openList?.takeIf { next.section != Section.Lists || held == null || next.list != null },
                openPool = next.openPool?.takeIf { next.section != Section.Money || held == null || next.pool != null },
                openPhoto = next.openPhoto?.takeIf { !photoGone },
                photoFull = next.photoFull?.takeIf { !photoGone },
            ),
        )
    }
    // A side chat opened on another section's name shows its chat: read it.
    val now = mutable.value.group
    if (now != null && now.id == id && now.section != open.section) return reloadGroup()
    reloadUnread()
}

/**
 * The members as far as the phone knows (`Core.knownMembers`): the
 * server's list when it answers, the last one it gave when it does not.
 * The devices that hold the keys are the server's to list, and are kept
 * as they were while it cannot be reached.
 */
internal suspend fun AppModel.reloadMembers() {
    val id = mutable.value.group?.id ?: return
    val me = mutable.value.userId
    val known = core.knownMembers(id)
    val members = known.members
    inGroup { g -> if (g.id == id) g.copy(members = members.map { MemberRow(it.userId, it.role, it.joinedAtMs, it.userId.take(8), it.userId == me) }) else g }
    if (!known.fresh) return
    val devices = core.listDevices(id).map { DeviceRow(it.deviceId, it.userId, it.userId.take(8), it.platform, it.fingerprint, it.thisDevice, it.userId == me && !it.thisDevice) }
    // A subgroup's members come from its parent: who of the parent is not in it yet, by the names they go by there.
    val parent = mutable.value.groups.firstOrNull { it.view.id == id }?.view?.parentGroupId
    val addable = if (parent == null) emptyList() else {
        val names = People(core.listObjectsOf(parent, listOf("MemberProfile"), null))
        core.knownMembers(parent).members.filter { m -> members.none { it.userId == m.userId } }.map { MemberRow(it.userId, it.role, it.joinedAtMs, names.name(it.userId), false) }
    }
    inGroup { g -> if (g.id == id) g.copy(devices = devices, addable = addable) else g }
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
        group.page != GroupPage.Sections -> showPage(GroupPage.Sections)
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

/** Shows one section's list, read from the store now, which marks what is in it as seen. */
suspend fun AppModel.showSection(section: Section) = quiet {
    inGroup { if (section in it.sections) it.copy(page = GroupPage.Sections, section = section, openPhoto = null, photoFull = null) else it }
    reloadGroup()
}

/**
 * The unread counts as the core has them (`Core.unread`, `unreadCounts`),
 * after telling it what is on the screen: a section that is shown is seen
 * (`markSeen`), and only while the app itself is in view.
 */
internal suspend fun AppModel.reloadUnread() {
    val open = mutable.value.group
    if (open != null && visible && open.page == GroupPage.Sections && mutable.value.screen is Screen.Group) {
        core.markSeen(open.id, open.section.counted)
    }
    val totals = core.unreadCounts().associate { it.groupId to it.total.toInt() }
    val sections = open?.let { group ->
        val counted = core.unread(group.id).sections.associate { it.section to it.count.toInt() }
        Section.entries.mapNotNull { section -> counted[section.counted]?.takeIf { it > 0 }?.let { section to it } }.toMap()
    }
    mutable.update { s ->
        s.copy(
            groups = s.groups.map { it.copy(unread = totals[it.view.id] ?: 0) },
            group = s.group?.let { if (it.id == open?.id) it.copy(unread = sections.orEmpty()) else it },
        )
    }
}

/** Shows the sections, or one of the pages beside them: the members, the invite, the settings. */
suspend fun AppModel.showPage(page: GroupPage) = quiet {
    inGroup { it.copy(page = page) }
    reloadGroup()
}
