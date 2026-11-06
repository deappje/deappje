package com.deappje.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.deappje.android.media.rememberFilePicker
import com.deappje.android.media.viewFile
import com.deappje.android.model.Amounts
import com.deappje.android.model.CurrencyRow
import com.deappje.android.model.ExpenseForm
import com.deappje.android.model.ExpenseRow
import com.deappje.android.model.GroupState
import com.deappje.android.model.MemberRow
import com.deappje.android.model.Picked
import com.deappje.android.model.PoolRow
import com.deappje.android.model.TicketShareRow
import com.deappje.android.model.UiState
import com.deappje.android.model.addSettlement
import com.deappje.android.model.addTicketShare
import com.deappje.android.model.archivePool
import com.deappje.android.model.attachTicketFile
import com.deappje.android.model.closeFile
import com.deappje.android.model.createPool
import com.deappje.android.model.deleteExpense
import com.deappje.android.model.deleteSettlement
import com.deappje.android.model.dayOf
import com.deappje.android.model.openPool
import com.deappje.android.model.openTicketFile
import com.deappje.android.model.saveExpense
import com.deappje.android.model.setShareStatus
import com.deappje.android.model.settleUp
import com.deappje.android.model.split
import com.deappje.android.model.transferShare
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import uniffi.deappje_core.ExpenseKind
import uniffi.deappje_core.ShareStatus
import uniffi.deappje_core.Split
import uniffi.deappje_core.Uuid

private val moneyDate = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)

/**
 * Money: the pools, the general pool first, and a pool's expenses and
 * settlements. Who owes whom is the core's balance derivation and comes
 * with it; nothing here adds up.
 */
@Composable
fun MoneySection(state: UiState, group: GroupState, run: Run) {
    val context = LocalContext.current
    // A ticket's file the model fetched goes to whatever shows its kind.
    LaunchedEffect(group.openFile) {
        group.openFile?.let { file ->
            if (!viewFile(context, file.name, file.mediaType, file.bytes)) run { notice("No app on this phone opens that file.") }
            run { closeFile() }
        }
    }
    val pool = group.pool
    if (pool != null) {
        Pool(state, group, pool, run)
        return
    }
    var creating by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        if (group.canWrite) TextButton(onClick = { creating = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("New pool") }
        LazyColumn {
            items(group.pools, key = { it.id }) { row ->
                ListItem(
                    headlineContent = { Text(row.title) },
                    supportingContent = {
                        Text(
                            listOfNotNull(
                                when {
                                    row.archived -> "Archived"
                                    row.general -> "Everything that has no pool of its own"
                                    else -> "Settled on its own"
                                },
                                // Whether everyone is even is the core's to say, and only of a pool with something in it.
                                if (row.expenses.isEmpty() && row.settlements.isEmpty()) null else if (row.settled) "everyone is even" else "not settled yet",
                            ).joinToString(" · "),
                        )
                    },
                    modifier = Modifier.clickable { run { openPool(row.id) } },
                )
            }
        }
    }
    if (creating) {
        TextDialog("New pool", "Title", "", onDismiss = { creating = false }, onSave = { title -> run { createPool(title) }; creating = false }, save = "Create", singleLine = true)
    }
}

/** One pool: its expenses newest first, then its settlements. */
@Composable
private fun Pool(state: UiState, group: GroupState, pool: PoolRow, run: Run) {
    // The expense in the form: its id (null for a new one) and the row it was opened from.
    var editing by remember { mutableStateOf<Pair<Uuid?, ExpenseRow?>?>(null) }
    var settling by remember { mutableStateOf(false) }
    // The currency whose proposed payments wait for a yes.
    var proposing by remember { mutableStateOf<CurrencyRow?>(null) }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(horizontal = 8.dp)) {
            TextButton(onClick = { run { openPool(null) } }) { Text("Pools") }
            // Archiving is offered when the core says the pool may be: settled, with something in it, and not the general pool.
            if (group.canWrite && pool.archivable) TextButton(onClick = { run { archivePool(pool.id, true) } }) { Text("Archive") }
            if (group.canWrite && pool.archived) TextButton(onClick = { run { archivePool(pool.id, false) } }) { Text("Bring back") }
        }
        Text(pool.title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 16.dp))
        if (group.canWrite) {
            Row(Modifier.padding(horizontal = 8.dp)) {
                TextButton(onClick = { editing = null to null }, enabled = group.members.isNotEmpty()) { Text("Add an expense") }
                TextButton(onClick = { settling = true }, enabled = group.members.size > 1) { Text("Record a payment") }
            }
        }
        if (pool.expenses.isEmpty() && pool.settlements.isEmpty()) Empty("Nothing in this pool yet.")
        LazyColumn {
            items(pool.currencies, key = { "balances/${it.currency}" }) { currency -> Balances(group, currency, state.busy) { proposing = currency } }
            if (pool.skipped > 0) {
                item(key = "skipped") {
                    Text(
                        if (pool.skipped == 1) "One expense does not add up and is not counted." else "${pool.skipped} expenses do not add up and are not counted.",
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.padding(horizontal = 16.dp),
                    )
                }
            }
            items(pool.expenses, key = { it.id }) { expense -> ExpenseCard(state, group, expense, run) { editing = expense.id to expense } }
            items(pool.settlements, key = { it.id }) { settlement ->
                ListItem(
                    headlineContent = { Text("${settlement.fromName} paid ${settlement.toName} ${Amounts.format(settlement.amount, settlement.currency)}") },
                    supportingContent = { Text(listOfNotNull(moneyDate.format(dayOf(settlement.dateMs)), if (settlement.pending) "sending" else null).joinToString(" · ")) },
                    // A settlement is never edited: undoing it is deleting it.
                    trailingContent = if (group.canWrite) ({ TextButton(onClick = { run { deleteSettlement(settlement.id) } }) { Text("Delete") } }) else null,
                )
            }
        }
    }
    editing?.let { (id, row) ->
        ExpenseDialog(group.members, row, state.busy, onDismiss = { editing = null }, onSave = { form -> run { saveExpense(pool.id, id, form) }; editing = null }, onDelete = { id?.let { run { deleteExpense(it) } }; editing = null })
    }
    proposing?.let { currency ->
        AlertDialog(
            onDismissRequest = { proposing = null },
            title = { Text("Settle up") },
            text = {
                Column {
                    Text("This writes down these payments as made today. Money does not move here: make them outside the app.")
                    currency.settleUp.forEach { Text("${it.fromName} pays ${it.toName} ${Amounts.format(it.amount, currency.currency)}", style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 8.dp)) }
                }
            },
            confirmButton = { TextButton(onClick = { run { settleUp(pool.id, currency.currency) }; proposing = null }) { Text("They are made") } },
            dismissButton = { TextButton(onClick = { proposing = null }) { Text("Cancel") } },
        )
    }
    if (settling) {
        SettlementDialog(group.members, pool.expenses.firstOrNull()?.currency ?: DEFAULT_CURRENCY, state.busy, onDismiss = { settling = false }) { from, to, amount, currency, date ->
            run { addSettlement(pool.id, from, to, amount, currency, date) }
            settling = false
        }
    }
}

private const val DEFAULT_CURRENCY = "EUR"

private fun Split.title(): String = when (this) {
    Split.EQUAL -> "split equally"
    Split.WEIGHTS -> "split by weights"
    Split.EXACT -> "split in exact amounts"
}

/** A pool's balances in one currency, as the core derives them: who is owed, who owes, and the payments that would settle it. */
@Composable
private fun Balances(group: GroupState, currency: CurrencyRow, busy: Boolean, onSettle: () -> Unit) {
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Column(Modifier.padding(16.dp)) {
            Text("Spent in all: ${Amounts.format(currency.total, currency.currency)}", style = MaterialTheme.typography.titleSmall)
            currency.balances.forEach { balance ->
                Text(
                    when {
                        balance.net > 0 -> "${balance.name} is owed ${Amounts.format(balance.net, currency.currency)}"
                        balance.net < 0 -> "${balance.name} owes ${Amounts.format(-balance.net, currency.currency)}"
                        else -> "${balance.name} is even"
                    },
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            if (currency.settleUp.isEmpty()) {
                Text("Everyone is even.", style = MaterialTheme.typography.bodySmall)
            } else {
                Text("To settle: " + currency.settleUp.joinToString { "${it.fromName} pays ${it.toName} ${Amounts.format(it.amount, currency.currency)}" }, style = MaterialTheme.typography.bodySmall)
                if (group.canWrite) TextButton(onClick = onSettle, enabled = !busy) { Text("Settle up") }
            }
        }
    }
}

@Composable
private fun ExpenseCard(state: UiState, group: GroupState, expense: ExpenseRow, run: Run, onEdit: () -> Unit) {
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Column(Modifier.padding(16.dp)) {
            Text(expense.description.ifBlank { if (expense.kind == ExpenseKind.TICKET) "Tickets" else "An expense" }, style = MaterialTheme.typography.titleMedium)
            Text(Amounts.format(expense.amount, expense.currency), style = MaterialTheme.typography.bodyLarge)
            Text(
                listOfNotNull(
                    "paid by ${expense.paidByName}",
                    expense.split.title() + " among " + expense.participants.joinToString { p ->
                        when (expense.split) {
                            Split.EQUAL -> p.name
                            Split.WEIGHTS -> "${p.name} (${p.share})"
                            Split.EXACT -> "${p.name} (${Amounts.format(p.share, expense.currency)})"
                        }
                    },
                    moneyDate.format(dayOf(expense.dateMs)),
                    if (expense.pending) "sending" else null,
                ).joinToString(" · "),
                style = MaterialTheme.typography.bodySmall,
            )
            if (expense.owes.isNotEmpty()) {
                Text("Shares: " + expense.owes.joinToString { "${it.name} ${Amounts.format(it.amount, expense.currency)}" }, style = MaterialTheme.typography.bodySmall)
            }
            if (expense.kind == ExpenseKind.TICKET) Tickets(state, group, expense, run)
            if (group.canWrite && expense.editable) TextButton(onClick = onEdit) { Text("Edit") }
        }
    }
}

/** The tickets of a ticket expense: who holds each, where it stands, its file. */
@Composable
private fun Tickets(state: UiState, group: GroupState, expense: ExpenseRow, run: Run) {
    var adding by remember { mutableStateOf(false) }
    Column(Modifier.padding(top = 8.dp)) {
        expense.shares.forEach { share -> Ticket(group, share, run) }
        if (group.canWrite) TextButton(onClick = { adding = true }) { Text("Add a ticket") }
    }
    if (adding) {
        var holder by remember { mutableStateOf<Uuid?>(group.members.firstOrNull { it.me }?.userId) }
        var name by remember { mutableStateOf("") }
        var file by remember { mutableStateOf<Picked?>(null) }
        val pick = rememberFilePicker { file = it }
        AlertDialog(
            onDismissRequest = { adding = false },
            title = { Text("A ticket") },
            text = {
                Column {
                    Choice("For", group.members.map<MemberRow, Pair<Uuid?, String>> { it.userId to it.name } + (null to "Someone who is not in the group"), holder) { holder = it }
                    if (holder == null) OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("Their name") }, singleLine = true)
                    TextButton(onClick = pick) { Text(if (file == null) "Choose the ticket's file" else "File chosen, choose another") }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { val (h, n, f) = Triple(holder, name, file); run { addTicketShare(expense.id, h, n, f) }; adding = false },
                    enabled = (holder != null || name.isNotBlank()) && !state.busy,
                ) { Text("Add") }
            },
            dismissButton = { TextButton(onClick = { adding = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Ticket(group: GroupState, share: TicketShareRow, run: Run) {
    val attach = rememberFilePicker { file -> run { attachTicketFile(share.id, file) } }
    Column(Modifier.padding(vertical = 4.dp)) {
        Text(
            listOfNotNull(
                if (share.mine) "Your ticket" else "${share.holder}'s ticket",
                when (share.status) {
                    ShareStatus.HELD -> null
                    ShareStatus.OFFERED -> "offered"
                    ShareStatus.USED -> "used"
                },
                // The file by the name its reference carries; one from before references had names is just there.
                if (share.file == null) "no file yet" else share.file.name.takeIf { it.isNotEmpty() },
                if (share.pending) "sending" else null,
            ).joinToString(" · "),
            style = MaterialTheme.typography.bodyMedium,
        )
        Row {
            if (share.file != null) TextButton(onClick = { run { openTicketFile(share.id) } }) { Text("Open") }
            if (group.canWrite) {
                if (share.file == null) TextButton(onClick = attach) { Text("Add its file") }
                Pick("Give to", group.members.filter { it.userId != share.holderUserId }.map { it.userId to it.name }) { to -> run { transferShare(share.id, to) } }
                Choice("Is", listOf(ShareStatus.HELD to "held", ShareStatus.OFFERED to "offered", ShareStatus.USED to "used"), share.status) { status -> run { setShareStatus(share.id, status) } }
            }
        }
    }
}

/** The expense form. Whether the amounts add up is the core's to say, and it says so. */
@Composable
private fun ExpenseDialog(members: List<MemberRow>, row: ExpenseRow?, busy: Boolean, onDismiss: () -> Unit, onSave: (ExpenseForm) -> Unit, onDelete: () -> Unit) {
    var description by remember { mutableStateOf(row?.description.orEmpty()) }
    var currency by remember { mutableStateOf(row?.currency ?: DEFAULT_CURRENCY) }
    var amount by remember { mutableStateOf(row?.let { Amounts.format(it.amount, it.currency).substringBefore(' ') }.orEmpty()) }
    var paidBy by remember { mutableStateOf(row?.paidBy ?: members.firstOrNull { it.me }?.userId ?: members.first().userId) }
    var split by remember { mutableStateOf(row?.split ?: Split.EQUAL) }
    var kind by remember { mutableStateOf(row?.kind ?: ExpenseKind.EXPENSE) }
    var date by remember { mutableStateOf(row?.let { dayOf(it.dateMs) } ?: LocalDate.now()) }
    // Who is in, and what each one's weight or exact amount is, as typed.
    var among by remember { mutableStateOf(row?.participants?.map { it.userId }?.toSet() ?: members.map { it.userId }.toSet()) }
    var shares by remember {
        mutableStateOf(
            row?.participants.orEmpty().associate { p ->
                p.userId to if (row?.split == Split.EXACT) Amounts.format(p.share, row.currency).substringBefore(' ') else p.share.toString()
            },
        )
    }
    val parsed = Amounts.parse(amount, currency)
    fun share(user: Uuid): Long = when (split) {
        Split.EQUAL -> 0
        Split.WEIGHTS -> shares[user]?.trim()?.toLongOrNull() ?: 1
        Split.EXACT -> shares[user]?.let { Amounts.parse(it, currency) } ?: 0
    }
    fun form() = ExpenseForm(description, parsed ?: 0, currency, paidBy, members.filter { it.userId in among }.map { it.userId to share(it.userId) }, split, kind, date)
    val model = LocalModel.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (row == null) "An expense" else "Expense") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedTextField(value = description, onValueChange = { description = it }, label = { Text("What for") }, singleLine = true)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    OutlinedTextField(value = amount, onValueChange = { amount = it }, label = { Text("Amount") }, singleLine = true, modifier = Modifier.weight(1f))
                    OutlinedTextField(value = currency, onValueChange = { currency = it.uppercase().take(3) }, label = { Text("Currency") }, singleLine = true, modifier = Modifier.padding(start = 8.dp).width(110.dp))
                }
                Choice("Paid by", members.map { it.userId to it.name }, paidBy) { paidBy = it }
                DayField("On", date) { date = it }
                Choice("Kind", listOf(ExpenseKind.EXPENSE to "An expense", ExpenseKind.TICKET to "Tickets, one each"), kind) {
                    kind = it
                    if (it == ExpenseKind.TICKET) split = Split.EQUAL
                }
                if (kind == ExpenseKind.EXPENSE) {
                    Choice("Split", listOf(Split.EQUAL to "Equally", Split.WEIGHTS to "By weights", Split.EXACT to "In exact amounts"), split) { split = it }
                }
                Text("Among", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 8.dp))
                members.forEach { member ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = member.userId in among, onCheckedChange = { among = if (it) among + member.userId else among - member.userId })
                        Text(member.name, modifier = Modifier.weight(1f))
                        if (split != Split.EQUAL && member.userId in among) {
                            OutlinedTextField(
                                value = shares[member.userId].orEmpty(),
                                onValueChange = { shares = shares + (member.userId to it) },
                                label = { Text(if (split == Split.WEIGHTS) "Weight" else "Amount") },
                                singleLine = true,
                                modifier = Modifier.width(120.dp),
                            )
                        }
                    }
                }
                if (parsed == null) Text("Type the amount, like 12.50.", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                // What each would bear, as the core splits the form as it stands; nothing while it does not add up.
                val shares = model.split(form())
                if (shares.isNotEmpty()) {
                    Text("Shares: " + shares.joinToString { "${it.name} ${Amounts.format(it.amount, currency)}" }, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
                } else if (parsed != null && among.isNotEmpty()) {
                    Text("This does not add up yet.", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { onSave(form()) },
                enabled = parsed != null && among.isNotEmpty() && !busy,
            ) { Text("Save") }
        },
        dismissButton = {
            Row {
                if (row != null) TextButton(onClick = onDelete) { Text("Delete") }
                TextButton(onClick = onDismiss) { Text("Cancel") }
            }
        },
    )
}

/** A payment made outside the app, written down. */
@Composable
private fun SettlementDialog(members: List<MemberRow>, initialCurrency: String, busy: Boolean, onDismiss: () -> Unit, onSave: (Uuid, Uuid, Long, String, LocalDate) -> Unit) {
    val me = members.firstOrNull { it.me }?.userId ?: members.first().userId
    var from by remember { mutableStateOf(me) }
    var to by remember { mutableStateOf(members.first { it.userId != me }.userId) }
    var currency by remember { mutableStateOf(initialCurrency) }
    var amount by remember { mutableStateOf("") }
    var date by remember { mutableStateOf(LocalDate.now()) }
    val parsed = Amounts.parse(amount, currency)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("A payment") },
        text = {
            Column {
                Text("Money does not move here: this writes down a payment made outside the app.", style = MaterialTheme.typography.bodySmall)
                Choice("From", members.map { it.userId to it.name }, from) { from = it }
                Choice("To", members.map { it.userId to it.name }, to) { to = it }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    OutlinedTextField(value = amount, onValueChange = { amount = it }, label = { Text("Amount") }, singleLine = true, modifier = Modifier.weight(1f))
                    OutlinedTextField(value = currency, onValueChange = { currency = it.uppercase().take(3) }, label = { Text("Currency") }, singleLine = true, modifier = Modifier.padding(start = 8.dp).width(110.dp))
                }
                DayField("On", date) { date = it }
                if (from == to) Text("A payment is between two people.", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = { TextButton(onClick = { onSave(from, to, parsed ?: 0, currency, date) }, enabled = parsed != null && from != to && !busy) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
