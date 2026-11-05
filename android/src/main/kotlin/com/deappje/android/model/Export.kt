package com.deappje.android.model

import kotlinx.coroutines.flow.update
import uniffi.deappje_core.ExportBundle
import uniffi.deappje_core.Uuid

/**
 * A file on its way out of the app: the core's export bundle, as it is,
 * until the screen has handed it to the share sheet.
 */
class Outgoing(val fileName: String, val mimeType: String, val bytes: ByteArray)

private fun AppModel.hand(bundle: ExportBundle) = mutable.update { it.copy(outgoing = Outgoing(bundle.fileName, bundle.mimeType, bundle.bytes)) }

/**
 * Exports a group, the open one unless another is named (one that is
 * gone and still held): everything this phone holds of it as the archive
 * the core makes (`Core.exportGroup`), for the share sheet. Asks the
 * server nothing, so it works offline.
 */
suspend fun AppModel.exportGroup(groupId: Uuid? = null) = act {
    val id = groupId ?: mutable.value.group?.id ?: return@act
    hand(core.exportGroup(id))
}

/** Exports everything this phone holds, every group in one archive (`Core.exportAll`): the backup, since the server keeps nothing for long. */
suspend fun AppModel.exportAll() = act { hand(core.exportAll()) }

/** The screen handed the file over. */
fun AppModel.handedOver() = mutable.update { it.copy(outgoing = null) }
