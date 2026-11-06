import DeappjeCore
import Foundation
import Observation

/// One group's todo lists and their items.
@MainActor
@Observable
public final class ListsModel: SectionModel {
    /// Lists and their items.
    public override var kinds: [ObjectKind] {
        [.todoList, .todoItem]
    }

    /// The calendar a due date is a day of.
    public var calendar = Calendar.current

    /// A due date as it is written: its day's midnight in UTC.
    public func dueDay(_ date: Date) -> Int64 {
        Days.utcMidnight(of: date, in: calendar)
    }

    /// The todo lists, oldest first.
    public var lists: [ObjectView] {
        snapshot.all(.todoList).sorted(by: GroupSnapshot.oldestFirst)
    }

    /// The list's title.
    public static func title(of list: ObjectView) -> String {
        list.body.todoList?.title ?? ""
    }

    /// A list's items in `pos` order.
    public func items(of list: Uuid) -> [ObjectView] {
        snapshot.children(of: list, .todoItem).sorted { a, b in
            ((a.body.todoItem?.pos ?? 0), a.id) < ((b.body.todoItem?.pos ?? 0), b.id)
        }
    }

    /// A new list.
    @discardableResult
    public func createList(title: String) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .todoList(TodoList(title: title))) }
    }

    /// A new title for a list.
    public func rename(_ list: Uuid, title: String) async throws {
        try await write { try await core.editObject(groupId: groupId, id: list, body: .todoList(TodoList(title: title))) }
    }

    /// A new item at the end of a list.
    @discardableResult
    public func addItem(to list: Uuid, text: String, assignee: Uuid? = nil, due: Int64? = nil) async throws -> Uuid {
        let last = items(of: list).last?.body.todoItem?.pos ?? 0
        return try await write {
            try await core.createObject(groupId: groupId, parentId: list, body: .todoItem(TodoItem(text: text, done: false, assignee: assignee, due: due, pos: last + 1)))
        }
    }

    private func change(_ item: Uuid, _ change: (inout TodoItem) -> Void) async throws {
        guard var body = snapshot[item]?.body.todoItem else { return }
        change(&body)
        try await write { try await core.editObject(groupId: groupId, id: item, body: .todoItem(body)) }
    }

    /// Ticks an item, or unticks it.
    public func toggle(_ item: Uuid) async throws {
        try await change(item) { $0.done.toggle() }
    }

    /// An item's text, who it is for and when it is due.
    public func update(_ item: Uuid, text: String, assignee: Uuid?, due: Int64?) async throws {
        try await change(item) {
            $0.text = text
            $0.assignee = assignee
            $0.due = due
        }
    }

    /// Moves an item to a place in its list (0 is the top). A move is one
    /// edit of the item's `pos`: between its new neighbours, or one past
    /// the end it moved to.
    public func move(_ item: Uuid, to index: Int) async throws {
        guard let list = snapshot[item]?.parentId else { return }
        let others = items(of: list).filter { $0.id != item }.compactMap { $0.body.todoItem?.pos }
        let place = min(max(index, 0), others.count)
        let before = place > 0 ? others[place - 1] : nil
        let after = place < others.count ? others[place] : nil
        let pos: Double
        switch (before, after) {
        case let (before?, after?): pos = (before + after) / 2
        case let (before?, nil): pos = before + 1
        case let (nil, after?): pos = after - 1
        case (nil, nil): pos = 1
        }
        try await change(item) { $0.pos = pos }
    }
}
