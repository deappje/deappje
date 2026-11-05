package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Uuid

/** An album as its tile shows it. */
class AlbumRow(
    val id: Uuid,
    val title: String,
    val coverPhotoId: Uuid?,
    /** The cover photo's thumbnail, when a cover is set and this phone holds it. */
    val cover: ByteArray?,
    val photos: List<PhotoRow>,
    val pending: Boolean,
)

/** The group's albums by title. */
internal fun albums(held: Held): List<AlbumRow> = held.objects
    .mapNotNull { o ->
        (o.body as? ObjectBody.Album)?.let { album ->
            val photos = held.photos(o.id)
            val cover = album.v1.coverPhotoId?.let { id -> photos.firstOrNull { it.id == id } }
            AlbumRow(o.id, album.v1.title, album.v1.coverPhotoId, cover?.thumbnail, photos, o.pending)
        }
    }
    .sortedBy { it.title.lowercase() }
