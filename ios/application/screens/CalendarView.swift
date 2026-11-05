import DeappjeCore
import SwiftUI

/// A group's events by date; a new one and an edit go through the form,
/// which refuses an end before its start.
struct CalendarView: View {
    @Bindable var calendar: CalendarModel
    @State private var creating = false
    @State private var editing: ObjectView?

    var body: some View {
        List {
            if calendar.days.isEmpty {
                Text("No events yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(calendar.days) { day in
                Section {
                    ForEach(day.events, id: \.id) { event in
                        EventRow(calendar: calendar, event: event)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if calendar.context.canWrite {
                                    editing = event
                                }
                            }
                            .accessibilityAddTraits(calendar.context.canWrite ? .isButton : [])
                            .swipeActions {
                                if calendar.context.canWrite {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        Task { try? await calendar.delete(event.id) }
                                    }
                                }
                            }
                    }
                } header: {
                    Text(title(of: day))
                }
            }
        }
        .refreshable { await calendar.settle() }
        .toolbar {
            if calendar.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New event", systemImage: "plus") { creating = true }
                }
            }
        }
        .sheet(isPresented: $creating) {
            EventForm(calendar: calendar, existing: nil)
        }
        .sheet(item: $editing) { event in
            EventForm(calendar: calendar, existing: event)
        }
    }

    private func title(of day: CalendarModel.Day) -> String {
        let parts = DateComponents(year: day.year, month: day.month, day: day.day)
        guard let date = calendar.calendar.date(from: parts) else { return day.id }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

/// One event in the list: when, what, where.
private struct EventRow: View {
    let calendar: CalendarModel
    let event: ObjectView

    var body: some View {
        if let body = event.body.event {
            VStack(alignment: .leading, spacing: 3) {
                Text(body.title)
                HStack(spacing: 8) {
                    Text(when(body))
                    if body.yearly {
                        Text("Every year")
                    }
                    if event.pending {
                        Image(systemName: "clock")
                            .accessibilityLabel("Not sent yet")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !body.location.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "mappin")
                            .accessibilityHidden(true)
                        Text(body.location)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func when(_ event: Event) -> String {
        let draft = calendar.draft(of: event)
        if event.allDay {
            if calendar.calendar.isDate(draft.starts, inSameDayAs: draft.ends) { return "All day" }
            return "All day, until \(draft.ends.formatted(.dateTime.day().month()))"
        }
        if calendar.calendar.isDate(draft.starts, inSameDayAs: draft.ends) {
            return "\(draft.starts.formatted(date: .omitted, time: .shortened)) to \(draft.ends.formatted(date: .omitted, time: .shortened))"
        }
        return "\(draft.starts.formatted(date: .omitted, time: .shortened)), until \(draft.ends.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// The form of an event, new or existing.
private struct EventForm: View {
    let calendar: CalendarModel
    let existing: ObjectView?
    @State private var draft: EventDraft
    @Environment(\.dismiss) private var dismiss

    init(calendar: CalendarModel, existing: ObjectView?) {
        self.calendar = calendar
        self.existing = existing
        if let event = existing?.body.event {
            _draft = State(initialValue: calendar.draft(of: event))
        } else {
            // The next whole hour, for an hour.
            let now = Date()
            let start = calendar.calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now
            _draft = State(initialValue: EventDraft(starts: start, ends: start.addingTimeInterval(3600)))
        }
    }

    private var problem: String? {
        draft.problem(calendar: calendar.calendar)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                    TextField("Location", text: $draft.location)
                }
                Section {
                    Toggle("All day", isOn: $draft.allDay)
                    DatePicker("Starts", selection: $draft.starts, displayedComponents: draft.allDay ? .date : [.date, .hourAndMinute])
                    DatePicker("Ends", selection: $draft.ends, displayedComponents: draft.allDay ? .date : [.date, .hourAndMinute])
                    Toggle("Every year", isOn: $draft.yearly)
                } footer: {
                    if let problem, !draft.title.isEmpty {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(existing == nil ? "New event" : "Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            if let existing {
                                try? await calendar.update(existing.id, draft)
                            } else {
                                _ = try? await calendar.create(draft)
                            }
                            dismiss()
                        }
                    }
                    .disabled(problem != nil)
                }
            }
        }
    }
}
