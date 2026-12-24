package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.LiveLocation
import uniffi.deappje_core.Uuid

// Live location (docs/01-deappje/08-map.md, "Live location"): this phone
// shares its position in a group for a set time, every fix goes to the
// core, which decides what is written (L4), and the members' positions are
// shown as the core answers them. Until the map exists they are words on
// the members page: who shares, how old the position is and until when,
// never where.

/** One position the phone's positioning took: where, how far off it may be, and when. */
data class Fix(val lat: Double, val lng: Double, val accuracyM: Double, val atMs: Long)

/** Whether the phone lets the app have its position. */
enum class PositionAccess {
    Allowed,

    /** The person did not allow the app the phone's location. */
    Refused,

    /** The phone's location is switched off, or the phone has no positioning the app uses. */
    Off,
}

/**
 * The phone's positioning, as sharing needs it: on while this phone
 * shares in any group, off otherwise. On a phone the platform's
 * `LocationManager` in a foreground service with its own notification
 * (location/), never Google's fused provider (L9); memory in a test.
 *
 * What it takes it hands back to the model: every fix to
 * [AppModel.locationFix], the first end among what it was started with to
 * [AppModel.refresh] (which ends what is due), and the notification's Stop
 * to [AppModel.stopAllSharing].
 */
interface Positioning {
    fun access(): PositionAccess

    /** Whether it was started and not stopped since. */
    val on: Boolean

    /**
     * Takes fixes until [stop], for the shares it is given: what its notice
     * says and when the first of them ends. Called again while on, it takes
     * the new ones. A phone starts it only while the app is in view.
     */
    fun start(sharing: List<SharingRow>)

    fun stop()
}

/** The positioning of a test: fixes are whatever the test hands over while it is on. */
class MemoryPositioning(@Volatile var access: PositionAccess = PositionAccess.Allowed) : Positioning {
    /** What it was last started with; nothing while it is off. */
    @Volatile var sharing: List<SharingRow> = emptyList()
        private set

    override fun access(): PositionAccess = access

    override val on: Boolean get() = sharing.isNotEmpty()

    override fun start(sharing: List<SharingRow>) {
        this.sharing = sharing
    }

    override fun stop() {
        sharing = emptyList()
    }
}

/** A group this phone shares its position in, and until when: what the notice on every screen says. */
data class SharingRow(val groupId: Uuid, val groupName: String?, val untilMs: Long)

/** How long a share lasts (L2): there is no sharing without an end. */
enum class ShareFor(val ms: Long, val title: String) {
    FifteenMinutes(15 * 60_000L, "15 minutes"),
    OneHour(60 * 60_000L, "1 hour"),
    EightHours(8 * 60 * 60_000L, "8 hours"),
}

/** A member's position as the members page says it: how old it is and until when it is shared, never where. */
data class MemberPosition(val recordedAtMs: Long, val ageMs: Long, val untilMs: Long)

internal fun LiveLocation.row() = MemberPosition(recordedAtMs, ageMs, untilMs)

/** What the person is asked before their position goes anywhere: what is shared, with whom, and for how long. */
fun shareQuestion(groupName: String?, choice: ShareFor): String =
    "For ${choice.title}, the members of ${groupName ?: "this group"} see where this phone is and how long ago it was there, " +
        "as it moves. Nobody else sees it: the server passes it on encrypted. It stops by itself after ${choice.title}, " +
        "and you can stop it sooner from the notice on every screen."

/** How long ago something was, in the words the members page uses. */
fun ago(ms: Long): String {
    val minutes = ms / 60_000
    return when {
        minutes < 1 -> "just now"
        minutes == 1L -> "1 minute ago"
        minutes < 60 -> "$minutes minutes ago"
        minutes < 120 -> "1 hour ago"
        else -> "${minutes / 60} hours ago"
    }
}

/**
 * Shares this phone's position in the open group for [choice]: asked of
 * the core with its end, after which positioning is on and every screen
 * says so. The first fix writes the position. Without the phone's leave
 * nothing is shared, and the person is told why.
 */
suspend fun AppModel.shareLocation(choice: ShareFor) = act {
    val group = mutable.value.group ?: return@act
    val positioning = positioning ?: return@act
    when (positioning.access()) {
        PositionAccess.Refused -> throw Refusal(
            "Your position is not shared: this phone does not let deappje use its location. " +
                "To share it, allow Location for deappje in the phone's settings, then share again.",
        )
        PositionAccess.Off -> throw Refusal("Your position is not shared: this phone's location is switched off. Switch it on and share again.")
        PositionAccess.Allowed -> {}
    }
    core.shareLocation(group.id, now() + choice.ms)
    refreshNow()
}

/** Stops sharing this phone's position in a group: it is taken down for everyone at the sync that follows at once. */
suspend fun AppModel.stopSharing(groupId: Uuid) = act {
    core.stopSharing(groupId)
    refreshNow()
}

/** Stops every share of this phone: the Stop of the positioning's own notification. */
suspend fun AppModel.stopAllSharing() = act {
    for (share in core.sharing()) core.stopSharing(share.groupId)
    if (mutable.value.signedIn) refreshNow() else reloadSharing()
}

/**
 * A fix from the phone's positioning. The core decides whether it is
 * written (at most once a minute, after 50 metres, L3) and whether a share
 * reached its end with it; what it wrote or ended goes out at once. A fix
 * the core does not take is no business of the person's: it is logged.
 */
suspend fun AppModel.locationFix(fix: Fix) = quiet {
    if (!mutable.value.signedIn) return@quiet
    val report = try {
        core.locationFix(fix.lat, fix.lng, fix.accuracyM, fix.atMs)
    } catch (e: CoreException) {
        log("a fix was not taken: ${AppModel.describe(e)}")
        return@quiet
    }
    if (report.ended.isNotEmpty()) tellSharingEnded(report.ended)
    if (report.written.isNotEmpty() || report.ended.isNotEmpty()) refreshNow()
}

/**
 * What this phone shares, as the core says it, on every screen; and the
 * positioning in step with it: off when nothing is shared, on while
 * something is. It is started only while the app is in view, since a
 * phone starts its foreground service then; one already on takes the new
 * shares wherever the app is.
 */
internal suspend fun AppModel.reloadSharing() {
    val names = mutable.value.groups.associate { it.view.id to it.name }
    val rows = if (mutable.value.signedIn) core.sharing().map { SharingRow(it.groupId, names[it.groupId], it.untilMs) } else emptyList()
    mutable.update { it.copy(sharing = rows) }
    val positioning = positioning ?: return
    when {
        rows.isEmpty() -> if (positioning.on) positioning.stop()
        visible || positioning.on -> positioning.start(rows)
    }
}

/** Says that a share ended without the person stopping it: its time was up, or they may no longer write in the group. */
internal fun AppModel.tellSharingEnded(groups: List<Uuid>) {
    val names = mutable.value.groups.associate { it.view.id to it.name }
    val named = groups.map { names[it] ?: "a group" }.distinct()
    notice("Sharing your position with ${named.joinToString(" and ")} has ended.")
}
