package com.deappje.android.model

import uniffi.deappje_core.Album
import uniffi.deappje_core.CoreException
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

suspend fun AppModel.createAlbum(title: String) = write { g -> core.createObject(g, null, ObjectBody.Album(Album(title.trim(), null))) }

suspend fun AppModel.renameAlbum(id: Uuid, title: String) = write { g ->
    val current = core.readObject(g, id)?.body as? ObjectBody.Album ?: return@write
    core.editObject(g, id, ObjectBody.Album(current.v1.copy(title = title.trim())))
}

/** Deletes an album and, by the core's cascade, its photos. */
suspend fun AppModel.deleteAlbum(id: Uuid) = write { g -> core.deleteObject(g, id) }

/** Makes [photo] the album's cover: what its tile shows. */
suspend fun AppModel.setCover(album: Uuid, photo: Uuid) = write { g ->
    val current = core.readObject(g, album)?.body as? ObjectBody.Album ?: return@write
    core.editObject(g, album, ObjectBody.Album(current.v1.copy(coverPhotoId = photo)))
}

/** Opens an album's photos; null goes back to the albums. */
fun AppModel.openAlbum(id: Uuid?) = inGroup { it.copy(openAlbum = id) }

/**
 * Shows a photo full size, wherever it hangs; null closes it. The
 * thumbnail is there at once; the file is downloaded and decrypted by the
 * core, and while the server cannot be reached the thumbnail stays.
 */
suspend fun AppModel.openPhoto(id: Uuid?) = quiet {
    inGroup { it.copy(openPhoto = id, photoFull = null) }
    val group = mutable.value.group ?: return@quiet
    val photoId = id ?: return@quiet
    val file = group.photo?.full ?: return@quiet
    var bytes: ByteArray? = null
    try {
        reaching { bytes = core.downloadFile(group.id, photoId, file) }
    } catch (e: CoreException.Api) {
        // The file is gone from the bucket (it expired): the thumbnail is what there is.
        if (e.code != "not_found") throw e
        notice("This photo's file is no longer on the server; a member who has it can bring it back.")
    }
    inGroup { if (it.openPhoto == photoId) it.copy(photoFull = bytes) else it }
}

/** Changes a photo's caption, its one editable part. */
suspend fun AppModel.captionPhoto(id: Uuid, caption: String) = write { g ->
    val current = core.readObject(g, id)?.body as? ObjectBody.Photo ?: return@write
    core.editObject(g, id, ObjectBody.Photo(current.v1.copy(caption = caption.trim())))
}

suspend fun AppModel.deletePhoto(id: Uuid) = write { g -> core.deleteObject(g, id) }
