package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.Birthday
import uniffi.deappje_core.MemberProfile
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/** A member of the group: what the server lists, and the profile the member wrote. */
class MemberRow(
    val userId: Uuid,
    /** `admin`, `member` or `viewer`. */
    val role: String,
    val joinedAtMs: Long,
    /** The name the member gave themselves, or the start of their id until they do. */
    val name: String,
    /** Whether this is the reader: a member edits only their own profile. */
    val me: Boolean,
    val birthday: Birthday? = null,
    val avatar: ByteArray? = null,
    /** Whether the member has written a profile here: until then [name] is the start of their id. */
    val hasProfile: Boolean = false,
    /** The member's position while they share it, as the core answers it: how old and until when. */
    val position: MemberPosition? = null,
) {
    /** The row with what the member's profile says, and their position as it is now. */
    internal fun with(people: People, position: MemberPosition? = this.position): MemberRow {
        val profile = people.profiles[userId]
        return MemberRow(userId, role, joinedAtMs, people.name(userId), me, profile?.birthday, profile?.avatar?.takeIf { it.isNotEmpty() }, profile != null, position)
    }
}

/** The roles a member can have, as the server names them. */
val ROLES: List<String> = listOf("admin", "member", "viewer")

/** Changes a member's role; the server refuses anyone but an admin, and the last admin's own demotion. */
suspend fun AppModel.setRole(user: Uuid, role: String) = act {
    val g = mutable.value.group?.id ?: return@act
    core.setMemberRole(g, user, role)
    refreshNow()
}

/**
 * Removes a member, then makes the group's next key so nothing written
 * from now on can be read with what the removed member holds
 * (docs/01-deappje/02-device.md).
 */
suspend fun AppModel.removeMember(user: Uuid) = act {
    val g = mutable.value.group?.id ?: return@act
    core.removeMember(g, user)
    core.rotateKeys(g)
    refreshNow()
}

/**
 * The reader's own profile in the open group: the name they go by and
 * their birthday. A member edits only their own; the picture stays unless
 * [setProfilePicture] changes it.
 */
suspend fun AppModel.saveProfile(displayName: String, birthday: Birthday?) = write { g ->
    val current = myProfile(g)
    // The profile is one object per member: creating it again edits it.
    core.createObject(g, null, ObjectBody.MemberProfile(MemberProfile(displayName.trim(), current?.avatar ?: ByteArray(0), birthday)))
}

/** The reader's picture in the open group, from a picked image: made small enough to travel in the profile. */
suspend fun AppModel.setProfilePicture(image: ByteArray) = write { g ->
    val current = myProfile(g) ?: throw Refusal("Choose the name you go by first.")
    core.createObject(g, null, ObjectBody.MemberProfile(current.copy(avatar = picture(image))))
}

private suspend fun AppModel.myProfile(groupId: Uuid): MemberProfile? {
    val me = mutable.value.userId ?: return null
    return (core.readObject(groupId, core.memberProfileId(groupId, me))?.body as? ObjectBody.MemberProfile)?.v1
}

/** A picked image as a profile's or a group's picture: within the 64 KiB a picture may be. */
internal fun AppModel.picture(image: ByteArray): ByteArray {
    val codec = images ?: throw Refusal("This build has no image codec.")
    val size = codec.size(image) ?: throw Refusal("That file is not an image this phone can read.")
    return Media.thumbnail(codec, image, size)
}

/** Leaves the open group: the phone forgets it and its keys, and the way is back to the groups. */
suspend fun AppModel.leaveGroup() = act {
    val g = mutable.value.group?.id ?: return@act
    core.leaveGroup(g)
    unmirror(g)
    files.forget(g)
    endNoteSessions()
    mutable.update { it.copy(screen = Screen.Groups, group = null) }
    refreshNow()
}

/** A device that holds the group's keys. */
data class DeviceRow(
    val deviceId: Uuid,
    val userId: Uuid,
    /** Whose it is, as the screens name them. */
    val userName: String,
    /** `android`, `ios` or `web`. */
    val platform: String,
    /** The code its screen shows. */
    val fingerprint: String,
    /** Whether it is the phone in hand. */
    val thisDevice: Boolean,
    /** Whether removing it is offered: a device of one's own that is not this one (this one signs out instead); the server refuses anyone else's. */
    val removable: Boolean,
)

/**
 * Removes a device of one's own from every group: it gets no more keys,
 * and each group it held a key of gets its next key at once, so what is
 * written from now on is not that device's to read.
 */
suspend fun AppModel.removeDevice(deviceId: Uuid) = act {
    val groups = core.removeDevice(deviceId)
    for (group in groups) core.rotateKeys(group)
    refreshNow()
}

/**
 * Adds a member of the parent group to the open subgroup, as a member or
 * a viewer; the server refuses anyone who is not in the parent. Their
 * devices ask for the subgroup's keys at their next sync and show up
 * under Approvals.
 */
suspend fun AppModel.addMember(user: Uuid, role: String = "member") = act {
    val g = mutable.value.group?.id ?: return@act
    core.addMember(g, user, role)
    refreshNow()
}

/**
 * Deletes the open group for everyone, with its subgroups: an admin's to
 * do, and the server refuses anyone else. Nothing of it is left on the
 * server or on this phone; the other members' phones keep their copy
 * until each forgets it.
 */
suspend fun AppModel.deleteGroup() = act {
    val g = mutable.value.group?.id ?: return@act
    val gone = mutable.value.groups.filter { it.view.id == g || it.view.parentGroupId == g }.map { it.view.id }
    core.deleteGroup(g)
    gone.forEach(::unmirror)
    gone.forEach(files::forget)
    endNoteSessions()
    mutable.update { it.copy(screen = Screen.Groups, group = null) }
    refreshNow()
}
