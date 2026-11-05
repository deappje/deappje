package com.deappje.android.model

import uniffi.deappje_core.GroupKind
import uniffi.deappje_core.GroupProfile
import uniffi.deappje_core.ObjectBody

/** The months a chat message is kept when the profile does not say: 12 (docs/01-deappje/06-object-types.md). */
const val DEFAULT_RETENTION_MONTHS = 12

/** The retention choices the settings page offers, in months; 0 keeps messages for good. */
val RETENTION_CHOICES: List<Int> = listOf(0, 1, 3, 6, 12, 24)

/** The group's profile as the settings page edits it. */
class GroupSettings(
    val name: String,
    val description: String,
    val avatar: ByteArray,
    /** How many months a chat message is kept; 0 for good. */
    val retentionMonths: Int,
    /** How a subgroup renders: a full group, or a side chat. */
    val kind: GroupKind,
)

/** Saves the group's name, description, message retention and kind; its picture stays unless [setGroupPicture] changes it. */
suspend fun AppModel.saveGroupSettings(name: String, description: String, retentionMonths: Int, kind: GroupKind) = write { g ->
    val id = core.groupProfileId(g)
    val current = (core.readObject(g, id)?.body as? ObjectBody.GroupProfile)?.v1
    val profile = ObjectBody.GroupProfile(GroupProfile(name.trim(), description.trim(), current?.avatar ?: ByteArray(0), retentionMonths.toUInt(), kind))
    // The profile is the group's one singleton: creating it again edits it.
    core.createObject(g, null, profile)
}

/** The group's picture, from a picked image: made small enough to travel in the profile. */
suspend fun AppModel.setGroupPicture(image: ByteArray) = write { g ->
    val current = (core.readObject(g, core.groupProfileId(g))?.body as? ObjectBody.GroupProfile)?.v1 ?: throw Refusal("Give the group a name first.")
    core.createObject(g, null, ObjectBody.GroupProfile(current.copy(avatar = picture(image))))
}
