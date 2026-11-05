package com.deappje.android.media

import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The platform's side of media (docs/01-deappje/01-architecture.md, "The
 * shells"): the system photo picker and the camera. Both hand back the
 * file's bytes as they are; the resize to the upload quality and the
 * thumbnail are the model's (model/Media.kt), and the core encrypts.
 * Neither needs a permission: the picker shows only what the person
 * chooses, and the camera app writes into a file this app lends it.
 */
class PhotoSources(val pick: () -> Unit, val shoot: () -> Unit)

/** The picker and the camera for one place that attaches photos; [onPhotos] gets what was chosen. */
@Composable
fun rememberPhotoSources(onPhotos: (List<ByteArray>) -> Unit): PhotoSources {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    fun read(uris: List<Uri>) {
        if (uris.isEmpty()) return
        scope.launch {
            val photos = withContext(Dispatchers.IO) { uris.mapNotNull { uri -> context.contentResolver.openInputStream(uri)?.use { it.readBytes() } } }
            if (photos.isNotEmpty()) onPhotos(photos)
        }
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(MAX_PICKED)) { uris -> read(uris) }
    // The file the camera writes into, kept across the camera's visit (the activity may be recreated meanwhile).
    var shot by rememberSaveable { mutableStateOf<String?>(null) }
    val camera = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { taken ->
        val path = shot
        shot = null
        if (path != null) {
            scope.launch {
                val bytes = withContext(Dispatchers.IO) {
                    val file = File(path)
                    val read = if (taken && file.length() > 0) file.readBytes() else null
                    file.delete()
                    read
                }
                if (bytes != null) onPhotos(listOf(bytes))
            }
        }
    }
    return remember(picker, camera) {
        PhotoSources(
            pick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
            shoot = {
                val file = shotFile(context)
                shot = file.absolutePath
                camera.launch(FileProvider.getUriForFile(context, authority(context), file))
            },
        )
    }
}

/** The most photos one visit to the picker brings back. */
private const val MAX_PICKED = 20

/** The FileProvider's authority (AndroidManifest.xml). */
fun authority(context: Context): String = context.packageName + ".files"

/** A fresh file under the cache's `shots/`, the one directory the FileProvider lends out (res/xml/file_paths.xml). */
private fun shotFile(context: Context): File {
    val dir = File(context.cacheDir, "shots").apply { mkdirs() }
    return File.createTempFile("shot", ".jpg", dir)
}
