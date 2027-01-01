import DeappjeCore
import SwiftUI

/// A group's calendar for one month, as the core derives it: events, a
/// yearly one on each of its years, members' birthdays. A new event and an
/// edit go through the form, which refuses an end before its start. The
/// switch at the top copies the group's calendar into the phone's own.
struct CalendarView: View {
    @Bindable var calendar: CalendarModel
    @State private var creating = false
    @State private var editing: ObjectView?
    @Environment(AppModel.self) private var app: AppModel?

    private var monthTitle: String {
        var style = Date.FormatStyle.dateTime.month(.wide).year()
        style.timeZone = calendar.calendar.timeZone
        return calendar.month.formatted(style)
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Button("Previous month", systemImage: "chevron.left") {
                        Task { await calendar.step(months: -1) }
                    }
                    .labelStyle(.iconOnly)
                    Spacer()
                    Text(monthTitle)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Next month", systemImage: "chevron.right") {
                        Task { await calendar.step(months: 1) }
                    }
                    .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                if let app {
                    MirrorSwitch(app: app, calendar: calendar)
                }
            }
            if calendar.days.isEmpty {
                Text("Nothing this month")
                    .foregroundStyle(.secondary)
            }
            ForEach(calendar.days) { day in
                Section {
                    ForEach(day.entries, id: \.key) { entry in
                        EntryRow(calendar: calendar, entry: entry)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if calendar.context.canWrite, let event = calendar.event(of: entry) {
                                    editing = event
                                }
                            }
                            .accessibilityAddTraits(calendar.context.canWrite && entry.kind == .event ? .isButton : [])
                            .swipeActions {
                                if calendar.context.canWrite, entry.kind == .event {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        Task { try? await calendar.delete(entry.objectId) }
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
        guard let date = Days.localDate(named: day.name, in: calendar.calendar) else { return day.name }
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        style.timeZone = calendar.calendar.timeZone
        return date.formatted(style)
    }
}

/// "Mirror into this phone's calendar": the switch, and why it did not go
/// when it did not.
private struct MirrorSwitch: View {
    let app: AppModel
    let calendar: CalendarModel
    @State private var busy = false
    /// The account this phone keeps new calendars in, when it is not the
    /// phone itself: read once, and said under the switch.
    @State private var account: String?

    var body: some View {
        let groupId = calendar.groupId
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Mirror into this phone's calendar", isOn: Binding(
                get: { app.calendarMirror.isOn(groupId) },
                set: { on in
                    busy = true
                    Task {
                        if on {
                            await app.calendarMirror.turnOn(groupId, title: app.groupNames[groupId] ?? "deappje")
                        } else {
                            await app.calendarMirror.turnOff(groupId)
                        }
                        busy = false
                    }
                }
            ))
            .disabled(busy)
            if let problem = app.calendarMirror.lastError {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text("The group's events and birthdays, in a calendar of their own on this phone. Other apps on this phone that may read your calendar can then read them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let account {
                    // The mirror leaves the group's encryption: on a phone
                    // that keeps its calendars in an account, the copy goes
                    // to that account too, and the person hears it here,
                    // before the switch and not after.
                    Text("This phone keeps new calendars in \u{201C}\(account)\u{201D}, so these events and birthdays are also copied to that account, where deappje's encryption does not protect them.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .task { account = await app.calendarMirror.accountOfNewCalendars() }
    }
}

/// One entry in the list: what, when, and what the core says of it (a
/// birthday and the age it brings, a yearly event's years).
private struct EntryRow: View {
    let calendar: CalendarModel
    let entry: CalendarEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if entry.kind == .birthday {
                    Image(systemName: "gift")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(entry.title)
            }
            HStack(spacing: 8) {
                Text(when)
                if let note = calendar.note(for: entry) {
                    Text(note)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !entry.location.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "mappin")
                        .accessibilityHidden(true)
                    Text(entry.location)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var when: String {
        let zone = calendar.calendar.timeZone
        if entry.allDay {
            guard entry.lastDay != entry.firstDay, let last = Days.localDate(named: entry.lastDay, in: calendar.calendar) else { return "All day" }
            var style = Date.FormatStyle.dateTime.day().month()
            style.timeZone = zone
            return "All day, until \(last.formatted(style))"
        }
        let (starts, ends) = (Date(timeIntervalSince1970: Double(entry.startsMs) / 1000), Date(timeIntervalSince1970: Double(entry.endsMs) / 1000))
        var time = Date.FormatStyle.dateTime.hour().minute()
        time.timeZone = zone
        if calendar.calendar.isDate(starts, inSameDayAs: ends) {
            return "\(starts.formatted(time)) to \(ends.formatted(time))"
        }
        var long = Date.FormatStyle.dateTime.day().month().hour().minute()
        long.timeZone = zone
        return "\(starts.formatted(time)), until \(ends.formatted(long))"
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
