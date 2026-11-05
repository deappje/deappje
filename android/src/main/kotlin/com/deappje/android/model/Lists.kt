package com.deappje.android.model

import uniffi.deappje_core.ObjectBody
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
