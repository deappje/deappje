package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid
import uniffi.deappje_core.VenueCategory

/** A venue someone recommends, with what the others say about it. */
data class VenueRow(
    val id: Uuid,
    val name: String,
    val category: VenueCategory,
    val address: String,
    val url: String,
    val notes: String,
    val author: Uuid,
    val authorName: String,
    val pending: Boolean,
    val comments: List<CommentRow>,
    val reactions: List<ReactionRow>,
)

/** The venues of one category. */
data class PlaceGroup(val category: VenueCategory, val venues: List<VenueRow>)

/** The order the categories are listed in. */
val CATEGORIES: List<VenueCategory> = listOf(VenueCategory.BAR, VenueCategory.PUB, VenueCategory.CLUB, VenueCategory.RESTAURANT, VenueCategory.OTHER)

/** A category as the screens name it. */
fun VenueCategory.title(): String = when (this) {
    VenueCategory.BAR -> "Bars"
    VenueCategory.PUB -> "Pubs"
    VenueCategory.CLUB -> "Clubs"
    VenueCategory.RESTAURANT -> "Restaurants"
    VenueCategory.OTHER -> "Other places"
}

/**
 * The group's venues by category, by name within one. A list, not a map:
 * no shell embeds a third party's map, and the map comes with tiles the
 * project serves itself (docs/01-deappje/07-shells.md).
 */
internal fun places(held: Held): List<PlaceGroup> {
    val venues = held.objects.mapNotNull { o ->
        (o.body as? ObjectBody.Venue)?.v1?.let { v ->
            VenueRow(o.id, v.name, v.category, v.address, v.url, v.notes, o.author, held.name(o.author), o.pending, held.comments(o.id), held.reactions(o.id))
        }
    }
    return CATEGORIES.mapNotNull { category ->
        venues.filter { it.category == category }.sortedBy { it.name.lowercase() }.takeIf { it.isNotEmpty() }?.let { PlaceGroup(category, it) }
    }
}
