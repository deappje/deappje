package com.deappje.android.model

import uniffi.deappje_core.Geo
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid
import uniffi.deappje_core.Venue
import uniffi.deappje_core.VenueCategory

/** A venue someone recommends, with what the others say about it. */
data class VenueRow(
    val id: Uuid,
    val name: String,
    val category: VenueCategory,
    val address: String,
    val url: String,
    val notes: String,
    /** Where it is, when someone typed its coordinates. */
    val geo: Geo?,
    val author: Uuid,
    val authorName: String,
    val pending: Boolean,
    val comments: List<CommentRow>,
    val reactions: List<ReactionRow>,
) {
    /**
     * Whether the card may open [url]. A member wrote it, so only a web
     * address opens; anything else (a dialler, another app's own scheme, a
     * file, an intent) is shown as text and goes nowhere.
     */
    val opensAsWebsite: Boolean
        get() = isWebAddress(url)
}

/** Whether [url] is an http or https address with something after the scheme. */
fun isWebAddress(url: String): Boolean {
    val text = url.trim()
    val scheme = text.substringBefore("://", "").lowercase()
    return (scheme == "https" || scheme == "http") && text.length > scheme.length + 3
}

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
            VenueRow(o.id, v.name, v.category, v.address, v.url, v.notes, v.geo, o.author, held.name(o.author), o.pending, held.comments(o.id), held.reactions(o.id))
        }
    }
    return CATEGORIES.mapNotNull { category ->
        venues.filter { it.category == category }.sortedBy { it.name.lowercase() }.takeIf { it.isNotEmpty() }?.let { PlaceGroup(category, it) }
    }
}

/** What the place form holds. */
data class VenueForm(
    val name: String,
    val category: VenueCategory = VenueCategory.OTHER,
    val address: String = "",
    val url: String = "",
    val notes: String = "",
    /** Where it is, as typed coordinates; picking it on a map comes with the map. */
    val latitude: String = "",
    val longitude: String = "",
) {
    /** Why this form is not saved, if it is not. */
    val problem: String? get() = if (name.isBlank()) "The place needs a name." else positionProblem(latitude, longitude)
}

/** The form a venue is edited in. */
fun VenueRow.form(): VenueForm = VenueForm(name, category, address, url, notes, geo?.lat?.toString().orEmpty(), geo?.lng?.toString().orEmpty())

/** Saves the form as a new venue, or over [id]. */
suspend fun AppModel.saveVenue(id: Uuid?, form: VenueForm) = write { g ->
    form.problem?.let { throw Refusal(it) }
    val venue = ObjectBody.Venue(Venue(form.name.trim(), form.category, form.address.trim(), position(form.latitude, form.longitude), form.url.trim(), form.notes.trim()))
    if (id == null) core.createObject(g, null, venue) else core.editObject(g, id, venue)
}

/** Deletes a venue and, by the core's cascade, what was said about it. */
suspend fun AppModel.deleteVenue(id: Uuid) = write { g -> core.deleteObject(g, id) }
