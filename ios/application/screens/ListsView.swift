import DeappjeCore
import SwiftUI

/// A group's todo lists: each list a section, its items in order with a
/// tick, who it is for and when it is due; an item is dragged to another
/// place in its list.
struct ListsView: View {
    @Bindable var lists: ListsModel
    @State private var creating = false
    @State private var renaming: ObjectView?
    @State private var editing: ObjectView?

    var body: some View {
        List {
            if lists.lists.isEmpty {
                Text("No lists yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(lists.lists, id: \.id) { list in
                Section {
                    let items = lists.items(of: list.id)
                    ForEach(items, id: \.id) { item in
                        TodoRow(lists: lists, item: item, edit: { editing = item })
                            .accessibilityAction(named: "Move up") {
                                if let index = items.firstIndex(where: { $0.id == item.id }), index > 0 {
                                    Task { try? await lists.move(item.id, to: index - 1) }
                                }
                            }
                            .accessibilityAction(named: "Move down") {
                                if let index = items.firstIndex(where: { $0.id == item.id }), index < items.count - 1 {
                                    Task { try? await lists.move(item.id, to: index + 1) }
                                }
                            }
                    }
                    .onMove { from, to in
                        // `to` counts the places before the item is taken
                        // out; the model's index counts them after.
                        guard lists.context.canWrite, let source = from.first else { return }
                        let moved = items[source].id
                        Task { try? await lists.move(moved, to: to > source ? to - 1 : to) }
                    }
                    .onDelete { offsets in
                        guard lists.context.canWrite else { return }
                        let gone = offsets.map { items[$0].id }
                        Task {
                            for id in gone {
                                try? await lists.delete(id)
                            }
                        }
                    }
                    // A viewer is offered neither the drag nor the swipe.
                    .moveDisabled(!lists.context.canWrite)
                    .deleteDisabled(!lists.context.canWrite)
                    if lists.context.canWrite {
                        AddItemRow { text in
                            _ = try? await lists.addItem(to: list.id, text: text)
                        }
                    }
                } header: {
                    HStack {
                        Text(ListsModel.title(of: list))
                        Spacer()
                        if lists.context.canWrite {
                            Menu {
                                Button("Rename", systemImage: "pencil") { renaming = list }
                                Button("Delete list", systemImage: "trash", role: .destructive) {
                                    Task { try? await lists.delete(list.id) }
                                }
                            } label: {
                                Label("List \(ListsModel.title(of: list))", systemImage: "ellipsis.circle")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                }
            }
        }
        .refreshable { await lists.settle() }
        .task { await lists.loadMembers() }
        .toolbar {
            if lists.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New list", systemImage: "plus") { creating = true }
                }
            }
        }
        .sheet(isPresented: $creating) {
            TextSheet(title: "New list", prompt: "Title", action: "Create", prose: true) { title in
                _ = try? await lists.createList(title: title)
            }
        }
        .sheet(item: $renaming) { list in
            EditTextSheet(title: "Rename list", prompt: "Title", text: ListsModel.title(of: list)) { title in
                try? await lists.rename(list.id, title: title)
            }
        }
        .sheet(item: $editing) { item in
            TodoItemSheet(lists: lists, item: item)
        }
    }
}

/// One item: the tick, the text, and under it who and when.
private struct TodoRow: View {
    let lists: ListsModel
    let item: ObjectView
    let edit: () -> Void

    var body: some View {
        let todo = item.body.todoItem
        HStack(alignment: .top, spacing: 10) {
            if lists.context.canWrite {
                Button {
                    Task { try? await lists.toggle(item.id) }
                } label: {
                    Image(systemName: todo?.done == true ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .foregroundStyle(todo?.done == true ? Color.accentColor : Color.secondary)
                .accessibilityLabel(todo?.done == true ? "Done" : "Not done")
                .accessibilityHint("Ticks or unticks \(todo?.text ?? "the item")")
            } else {
                // A viewer sees the tick and is offered none.
                Image(systemName: todo?.done == true ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(todo?.done == true ? "Done" : "Not done")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(todo?.text ?? "")
                    .strikethrough(todo?.done == true)
                    .foregroundStyle(todo?.done == true ? .secondary : .primary)
                HStack(spacing: 10) {
                    if let assignee = todo?.assignee {
                        HStack(spacing: 3) {
                            Image(systemName: "person")
                                .accessibilityHidden(true)
                            Text(lists.name(of: assignee))
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("For \(lists.name(of: assignee))")
                    }
                    if let due = todo?.due {
                        HStack(spacing: 3) {
                            Image(systemName: "calendar")
                                .accessibilityHidden(true)
                            Text(Days.text(due))
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if item.pending {
                        Image(systemName: "clock")
                            .accessibilityLabel("Not sent yet")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if lists.context.canWrite {
                edit()
            }
        }
    }
}

/// The field at the end of a list that adds an item.
private struct AddItemRow: View {
    let add: (String) async -> Void
    @State private var text = ""

    var body: some View {
        HStack {
            Image(systemName: "plus.circle")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Add an item", text: $text)
                .onSubmit {
                    let item = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !item.isEmpty else { return }
                    text = ""
                    Task { await add(item) }
                }
                .submitLabel(.done)
        }
    }
}

/// An item's text, who it is for and when it is due.
private struct TodoItemSheet: View {
    let lists: ListsModel
    let item: ObjectView
    @State private var text: String
    @State private var assignee: Uuid?
    @State private var hasDue: Bool
    @State private var due: Date
    @Environment(\.dismiss) private var dismiss

    init(lists: ListsModel, item: ObjectView) {
        self.lists = lists
        self.item = item
        let todo = item.body.todoItem
        _text = State(initialValue: todo?.text ?? "")
        _assignee = State(initialValue: todo?.assignee)
        _hasDue = State(initialValue: todo?.due != nil)
        _due = State(initialValue: todo?.due.map { Days.localDate(ofUtcDay: $0, in: lists.calendar) } ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Item", text: $text, axis: .vertical)
                Picker("For", selection: $assignee) {
                    Text("Nobody").tag(Uuid?.none)
                    ForEach(lists.members, id: \.userId) { member in
                        Text(lists.name(of: member.userId)).tag(Uuid?.some(member.userId))
                    }
                }
                Toggle("Due", isOn: $hasDue)
                if hasDue {
                    DatePicker("On", selection: $due, displayedComponents: .date)
                }
            }
            .navigationTitle("Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            let when = hasDue ? lists.dueDay(due) : nil
                            try? await lists.update(item.id, text: text.trimmingCharacters(in: .whitespacesAndNewlines), assignee: assignee, due: when)
                            dismiss()
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
