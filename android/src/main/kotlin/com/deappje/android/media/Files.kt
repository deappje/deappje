package com.deappje.android.media

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import com.deappje.android.model.Picked
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The system's document picker for one file of any kind (a ticket); [onFile] gets it with its name and kind. */
@Composable
fun rememberFilePicker(onFile: (Picked) -> Unit): () -> Unit {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) {
            scope.launch {
                val file = withContext(Dispatchers.IO) { picked(context, uri) }
                if (file != null) onFile(file)
            }
        }
    }
    return { picker.launch(arrayOf("*/*")) }
}

/**
 * Hands a decrypted file to whatever on this phone shows its kind: the
 * kind and the name its reference gives it, and for a file from before
 * references carried them, what its first bytes say. The bytes go into the
 * cache's `shared/` (lent out one file at a time by the FileProvider,
 * res/xml/file_paths.xml) and are overwritten by the next. The answer is
 * whether an app took it.
 */
fun viewFile(context: Context, name: String, mediaType: String, bytes: ByteArray): Boolean {
    val (sniffed, extension) = kind(bytes)
    val dir = File(context.cacheDir, "shared").apply { mkdirs() }
    dir.listFiles()?.forEach { it.delete() }
    val file = File(dir, name.replace(Regex("[^A-Za-z0-9._-]"), "_").ifEmpty { "file.$extension" }).apply { writeBytes(bytes) }
    val view = Intent(Intent.ACTION_VIEW)
        .setDataAndType(FileProvider.getUriForFile(context, authority(context), file), mediaType.ifEmpty { sniffed })
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    return try {
        context.startActivity(view)
        true
    } catch (_: ActivityNotFoundException) {
        false
    }
}

/**
 * Hands a file to the share sheet: the person chooses where it goes (a
 * file manager, a mail, a drive). The bytes go into the cache's `shared/`
 * as they are, under the name the file has.
 */
fun shareFile(context: Context, fileName: String, mimeType: String, bytes: ByteArray, title: String) {
    val dir = File(context.cacheDir, "shared").apply { mkdirs() }
    dir.listFiles()?.forEach { it.delete() }
    val file = File(dir, fileName.replace(Regex("[^A-Za-z0-9._-]"), "_")).apply { writeBytes(bytes) }
    val send = Intent(Intent.ACTION_SEND)
        .setType(mimeType)
        .putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(context, authority(context), file))
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, title).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
}

/** What a file is, by how it starts: an object's file reference names no type. */
private fun kind(bytes: ByteArray): Pair<String, String> {
    fun starts(vararg magic: Int) = bytes.size >= magic.size && magic.indices.all { bytes[it] == magic[it].toByte() }
    return when {
        starts(0x25, 0x50, 0x44, 0x46) -> "application/pdf" to "pdf"
        starts(0xFF, 0xD8, 0xFF) -> "image/jpeg" to "jpg"
        starts(0x89, 0x50, 0x4E, 0x47) -> "image/png" to "png"
        else -> "application/octet-stream" to "bin"
    }
}
