package com.deappje.android.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import com.deappje.android.media.rememberPhotoSources
import com.deappje.android.model.AlbumRow
import com.deappje.android.model.GroupState
import com.deappje.android.model.PhotoRow
import com.deappje.android.model.UiState
import com.deappje.android.model.addPhotos
import com.deappje.android.model.captionPhoto
import com.deappje.android.model.createAlbum
import com.deappje.android.model.deleteAlbum
import com.deappje.android.model.deletePhoto
import com.deappje.android.model.openAlbum
import com.deappje.android.model.openPhoto
import com.deappje.android.model.renameAlbum
import com.deappje.android.model.setCover

/** Photos: the albums with their covers, and an album's photos. */
@Composable
fun PhotosSection(state: UiState, group: GroupState, run: Run) {
    val album = group.album
    if (album != null) {
        AlbumPhotos(state, group, album, run)
        return
    }
    var creating by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        if (group.canWrite) TextButton(onClick = { creating = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("New album") }
        if (group.albums.isEmpty()) Empty("No albums yet.")
        LazyVerticalGrid(columns = GridCells.Adaptive(140.dp), modifier = Modifier.padding(horizontal = 12.dp)) {
            items(group.albums, key = { it.id }) { tile ->
                Column(Modifier.padding(4.dp).clickable { run { openAlbum(tile.id) } }) {
                    Thumb(tile.cover, 140.dp, description = "Cover of ${tile.title}")
                    Text(tile.title, style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 4.dp))
                    if (tile.pending) Text("sending", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
    if (creating) {
        TextDialog("New album", "Title", "", onDismiss = { creating = false }, onSave = { title -> run { createAlbum(title) }; creating = false }, save = "Create", singleLine = true)
    }
}

/** One album: its photos in the order they were added; add more, rename it, delete it. */
@Composable
private fun AlbumPhotos(state: UiState, group: GroupState, album: AlbumRow, run: Run) {
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    val sources = rememberPhotoSources { photos -> run { addPhotos(album.id, photos) } }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(horizontal = 8.dp)) {
            TextButton(onClick = { run { openAlbum(null) } }) { Text("Albums") }
            if (group.canWrite) {
                TextButton(onClick = { renaming = true }) { Text("Rename") }
                TextButton(onClick = { deleting = true }) { Text("Delete") }
            }
        }
        Text(album.title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 16.dp))
        if (group.canWrite) AttachRow(sources, 0) { }
        if (state.busy) Text("Working on it", style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp))
        if (album.photos.isEmpty()) Empty("No photos in this album yet.")
        LazyVerticalGrid(columns = GridCells.Adaptive(104.dp), modifier = Modifier.padding(horizontal = 12.dp)) {
            items(album.photos, key = { it.id }) { photo ->
                Thumb(photo.thumbnail, 104.dp, Modifier.padding(4.dp).clickable { run { openPhoto(photo.id) } }, photo.caption.ifBlank { "Photo by ${photo.authorName}" })
            }
        }
    }
    if (renaming) {
        TextDialog("Rename album", "Title", album.title, onDismiss = { renaming = false }, onSave = { title -> run { renameAlbum(album.id, title) }; renaming = false }, singleLine = true)
    }
    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text("Delete this album?") },
            text = { Text("Its photos go with it, on every device.") },
            confirmButton = { TextButton(onClick = { run { deleteAlbum(album.id) }; deleting = false }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { deleting = false }) { Text("Cancel") } },
        )
    }
}

/**
 * A photo full size, wherever it hangs: the thumbnail until the file is
 * downloaded and decrypted, its caption, its reactions and comments; from
 * an album, the way to make it the cover.
 */
@Composable
fun PhotoViewer(group: GroupState, photo: PhotoRow, run: Run) {
    var captioning by remember { mutableStateOf(false) }
    val bytes = group.photoFull ?: photo.thumbnail
    val bitmap = remember(bytes) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() }
    val inAlbum = group.albums.firstOrNull { it.id == photo.parentId }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Row(Modifier.padding(horizontal = 8.dp)) {
            TextButton(onClick = { run { openPhoto(null) } }) { Text("Close") }
            if (group.canWrite) {
                TextButton(onClick = { captioning = true }) { Text("Caption") }
                if (inAlbum != null && inAlbum.coverPhotoId != photo.id) TextButton(onClick = { run { setCover(inAlbum.id, photo.id) } }) { Text("Make cover") }
                if (photo.editable) TextButton(onClick = { run { deletePhoto(photo.id) } }) { Text("Delete") }
            }
        }
        if (bitmap != null) {
            Image(
                bitmap,
                contentDescription = photo.caption.ifBlank { "Photo by ${photo.authorName}" },
                contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxWidth().aspectRatio(photo.width.toFloat() / photo.height.coerceAtLeast(1)),
            )
        }
        Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
            if (photo.caption.isNotBlank()) Text(photo.caption, style = MaterialTheme.typography.bodyLarge)
            Text(byline(if (photo.own) "you" else photo.authorName, photo.authoredAtMs, false, photo.pending), style = MaterialTheme.typography.bodySmall)
            photo.takenAtMs?.let { Text("Taken ${time(it)}", style = MaterialTheme.typography.bodySmall) }
            if (inAlbum != null && inAlbum.coverPhotoId == photo.id) Text("The cover of ${inAlbum.title}", style = MaterialTheme.typography.bodySmall)
            if (group.photoFull == null && photo.full != null) Text("Fetching the full photo", style = MaterialTheme.typography.bodySmall)
            Reactions(photo.id, photo.reactions, group.canWrite, run)
            Comments(photo.id, photo.comments, group.canWrite, run)
        }
    }
    if (captioning) {
        var text by remember { mutableStateOf(photo.caption) }
        AlertDialog(
            onDismissRequest = { captioning = false },
            title = { Text("Caption") },
            text = { androidx.compose.material3.OutlinedTextField(value = text, onValueChange = { text = it }, label = { Text("Caption") }) },
            confirmButton = { TextButton(onClick = { val caption = text; run { captionPhoto(photo.id, caption) }; captioning = false }) { Text("Save") } },
            dismissButton = { TextButton(onClick = { captioning = false }) { Text("Cancel") } },
        )
    }
}
