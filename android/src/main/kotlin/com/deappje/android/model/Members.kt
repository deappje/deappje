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
) {
    /** The row with what the member's profile says. */
    internal fun with(held: Held): MemberRow {
        val profile = held.profiles[userId]
        return MemberRow(userId, role, joinedAtMs, held.name(userId), me, profile?.birthday, profile?.avatar?.takeIf { it.isNotEmpty() }, profile != null)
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
    noteDraft = null
    noteKnown = null
    mutable.update { it.copy(screen = Screen.Groups, group = null) }
    refreshNow()
}
