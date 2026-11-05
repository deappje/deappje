package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.TodoItem
import uniffi.deappje_core.TodoList
import uniffi.deappje_core.Uuid

/** An item of a todo list. */
data class TodoItemRow(
    val id: Uuid,
    val text: String,
    val done: Boolean,
    val assignee: Uuid?,
    val assigneeName: String?,
    val dueMs: Long?,
    /** The fractional index that orders the list. */
    val pos: Double,
    val pending: Boolean,
)

/** A todo list with its items in `pos` order. */
data class TodoListRow(val id: Uuid, val title: String, val items: List<TodoItemRow>, val pending: Boolean)

/** The group's todo lists by title. */
internal fun todoLists(held: Held): List<TodoListRow> = held.objects
    .mapNotNull { o ->
        (o.body as? ObjectBody.TodoList)?.let { list ->
            val items = held.under(o.id)
                .mapNotNull { i ->
                    (i.body as? ObjectBody.TodoItem)?.v1?.let {
                        TodoItemRow(i.id, it.text, it.done, it.assignee, it.assignee?.let(held::name), it.due, it.pos, i.pending)
                    }
                }
                .sortedWith(compareBy({ it.pos }, { it.id }))
            TodoListRow(o.id, list.v1.title, items, o.pending)
        }
    }
    .sortedBy { it.title.lowercase() }

suspend fun AppModel.createList(title: String) = write { g -> core.createObject(g, null, ObjectBody.TodoList(TodoList(title.trim()))) }

suspend fun AppModel.renameList(id: Uuid, title: String) = write { g -> core.editObject(g, id, ObjectBody.TodoList(TodoList(title.trim()))) }

/** Deletes a list and, by the core's cascade, its items. */
suspend fun AppModel.deleteList(id: Uuid) = write { g -> core.deleteObject(g, id) }

/** Opens a list's items; null goes back to the lists. */
fun AppModel.openList(id: Uuid?) = inGroup { it.copy(openList = id) }

/** A new item at the end of [list]. */
suspend fun AppModel.addItem(list: Uuid, text: String, assignee: Uuid? = null, dueMs: Long? = null) = write { g ->
    val last = mutable.value.group?.lists?.firstOrNull { it.id == list }?.items?.lastOrNull()?.pos ?: 0.0
    core.createObject(g, list, ObjectBody.TodoItem(TodoItem(text.trim(), false, assignee, dueMs, last + 1.0)))
}

/** Changes one field of an item and leaves the rest as it is: two phones changing different fields both keep theirs. */
private suspend fun AppModel.changeItem(id: Uuid, change: (TodoItem) -> TodoItem) = write { g ->
    val current = core.readObject(g, id)?.body as? ObjectBody.TodoItem ?: return@write
    core.editObject(g, id, ObjectBody.TodoItem(change(current.v1)))
}

/** Ticks an item, or unticks it. */
suspend fun AppModel.toggleItem(id: Uuid) = changeItem(id) { it.copy(done = !it.done) }

suspend fun AppModel.editItem(id: Uuid, text: String, assignee: Uuid?, dueMs: Long?) =
    changeItem(id) { it.copy(text = text.trim(), assignee = assignee, due = dueMs) }

suspend fun AppModel.deleteItem(id: Uuid) = write { g -> core.deleteObject(g, id) }

/**
 * Moves an item to [index] of its list (0 is first). A move is one `pos`
 * edit, a value between its new neighbours', so it never duplicates the
 * item and two moves of it settle on the later push.
 */
suspend fun AppModel.moveItem(id: Uuid, index: Int) {
    val others = mutable.value.group?.lists?.firstOrNull { list -> list.items.any { it.id == id } }?.items?.filter { it.id != id } ?: return
    val at = index.coerceIn(0, others.size)
    val before = others.getOrNull(at - 1)?.pos
    val after = others.getOrNull(at)?.pos
    val pos = when {
        before != null && after != null -> (before + after) / 2
        before != null -> before + 1.0
        after != null -> after - 1.0
        else -> 1.0
    }
    changeItem(id) { it.copy(pos = pos) }
}
