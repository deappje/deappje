package com.deappje.android.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.deappje.android.model.GroupState
import com.deappje.android.model.QrCode
import com.deappje.android.model.UiState
import com.deappje.android.model.createInvite

/**
 * An invite: who the joiner will be, how long the link works and for how
 * many; then the link, its QR, and the ways to hand it over.
 */
@Composable
fun InvitePage(state: UiState, group: GroupState, run: Run) {
    val context = LocalContext.current
    var role by remember { mutableStateOf("member") }
    var hours by remember { mutableStateOf<Int?>(7 * 24) }
    var uses by remember { mutableStateOf(0) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
        Text("Invite", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(vertical = 8.dp))
        Choice("They join as", listOf("member" to "a member", "viewer" to "a viewer, who reads only", "admin" to "an admin"), role) { role = it }
        Choice("The link works", listOf<Pair<Int?, String>>(24 to "for a day", 7 * 24 to "for a week", 30 * 24 to "for 30 days", null to "until you remove it"), hours) { hours = it }
        Choice("For", listOf(0 to "anyone who has it", 1 to "one person", 5 to "5 people", 10 to "10 people"), uses) { uses = it }
        Button(onClick = { val (r, h, u) = Triple(role, hours, uses); run { createInvite(r, h, u) } }, enabled = !state.busy, modifier = Modifier.padding(vertical = 8.dp)) { Text("Make the link") }
        group.invite?.let { invite ->
            QrImage(invite.qr, 240.dp, "The invite link as a QR code")
            SelectionContainer { Text(invite.link, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(vertical = 8.dp)) }
            Row {
                TextButton(onClick = {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, invite.link)
                    context.startActivity(Intent.createChooser(send, "Share the invite"))
                }) { Text("Share") }
                TextButton(onClick = {
                    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("deappje invite", invite.link))
                }) { Text("Copy") }
            }
            Text(
                "Show the code or send the link to the person. The part after # never reaches the server. Their device then shows up under Approvals, vouched for by this link.",
                style = MaterialTheme.typography.bodySmall,
            )
        }
    }
}

/** A QR code drawn dark on white whatever the theme, with the quiet zone a scanner needs around it. */
@Composable
fun QrImage(code: QrCode, size: Dp, description: String) {
    Canvas(Modifier.size(size).background(Color.White).semantics { contentDescription = description }) {
        val quiet = 4
        val cell = this.size.minDimension / (code.size + 2 * quiet)
        for (y in 0 until code.size) {
            for (x in 0 until code.size) {
                if (code.dark(x, y)) {
                    // A hair wider than a cell, so no seam shows between two dark modules.
                    drawRect(Color.Black, topLeft = Offset((x + quiet) * cell, (y + quiet) * cell), size = Size(cell + 0.5f, cell + 0.5f))
                }
            }
        }
    }
}
