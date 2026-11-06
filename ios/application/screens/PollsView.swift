import DeappjeCore
import SwiftUI

/// A group's polls: each with its options and the signed-in member's own
/// answer on them, which a tap changes.
struct PollsView: View {
    @Bindable var polls: PollsModel
    @State private var creating = false
    @State private var addingOption: ObjectView?

    var body: some View {
        List {
            if polls.polls.isEmpty {
                Text("No polls yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(polls.polls, id: \.id) { poll in
                Section {
                    let open = polls.takesAnswers(poll)
                    ForEach(polls.tally(of: poll.id)?.options ?? [], id: \.optionId) { option in
                        if poll.body.poll?.kind == .dates {
                            DateOptionRow(polls: polls, poll: poll, option: option, open: open)
                        } else {
                            ChoiceOptionRow(polls: polls, poll: poll, option: option, open: open)
                        }
                    }
                } header: {
                    HStack {
                        Text(poll.body.poll?.question ?? "")
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .textCase(nil)
                        Spacer()
                        if polls.context.canWrite {
                            Menu {
                                if poll.body.poll?.kind == .choice {
                                    Button("Add an option", systemImage: "plus") { addingOption = poll }
                                }
                                Button("Delete poll", systemImage: "trash", role: .destructive) {
                                    Task { try? await polls.delete(poll.id) }
                                }
                            } label: {
                                Label("Poll \(poll.body.poll?.question ?? "")", systemImage: "ellipsis.circle")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                } footer: {
                    PollFooter(polls: polls, poll: poll)
                }
            }
        }
        .refreshable { await polls.settle() }
        .toolbar {
            if polls.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New poll", systemImage: "plus") { creating = true }
                }
            }
        }
        .sheet(isPresented: $creating) {
            PollForm(polls: polls)
        }
        .sheet(item: $addingOption) { poll in
            TextSheet(title: "Add an option", prompt: "Option", action: "Add", prose: true) { text in
                try? await polls.addOption(to: poll.id, text: text)
            }
        }
    }
}

/// Who said yes to an option, and maybe: the names the core lists.
@MainActor
private func voters(_ option: OptionTally, _ polls: PollsModel) -> String {
    var parts: [String] = []
    if !option.yesVoters.isEmpty {
        parts.append(option.yesVoters.map { polls.name(of: $0) }.joined(separator: ", "))
    }
    if !option.maybeVoters.isEmpty {
        parts.append("maybe: " + option.maybeVoters.map { polls.name(of: $0) }.joined(separator: ", "))
    }
    return parts.joined(separator: "; ")
}

/// One option of a choice poll with the core's count: a tap answers yes,
/// a second tap takes the answer off. A viewer, and anyone once the poll
/// has closed, reads it and is offered no answer.
private struct ChoiceOptionRow: View {
    let polls: PollsModel
    let poll: ObjectView
    let option: OptionTally
    let open: Bool

    private var chosen: Bool {
        option.mine == .yes
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline) {
            let multi = poll.body.poll?.multi == true
            Image(systemName: multi ? (chosen ? "checkmark.square.fill" : "square") : (chosen ? "largecircle.fill.circle" : "circle"))
                .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.text)
                    .fontWeight(polls.isLeading(option.optionId, in: poll.id) ? .semibold : .regular)
                    .foregroundStyle(.primary)
                if !voters(option, polls).isEmpty {
                    Text(voters(option, polls))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("\(option.yes)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        // The whole row answers a tap, the gap between the text and the
        // count included: a plain button is otherwise only its drawn parts.
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.text)
        .accessibilityValue("\(option.yes) \(option.yes == 1 ? "vote" : "votes")\(polls.isLeading(option.optionId, in: poll.id) ? ", in the lead" : "")\(chosen ? ", your answer" : "")")
    }

    var body: some View {
        if open {
            Button {
                Task { try? await polls.answer(poll.id, option: option.optionId, chosen ? nil : .yes) }
            } label: {
                label
            }
            .buttonStyle(.plain)
        } else {
            label
        }
    }
}

/// One slot of a dates poll with the core's counts and, where the poll
/// takes answers, the member's own on it.
private struct DateOptionRow: View {
    let polls: PollsModel
    let poll: ObjectView
    let option: OptionTally
    let open: Bool

    private var when: String {
        guard let slot = option.slot else { return option.text }
        return Date(timeIntervalSince1970: Double(slot) / 1000).formatted(.dateTime.weekday(.abbreviated).day().month().hour().minute())
    }

    private static func title(_ answer: AnswerKind?) -> String {
        switch answer {
        case .yes?: "Yes"
        case .maybe?: "Maybe"
        case .no?: "No"
        case nil: "No answer"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(when)
                    .fontWeight(polls.isLeading(option.optionId, in: poll.id) ? .semibold : .regular)
                Spacer()
                if open {
                    Picker("Your answer for \(when)", selection: Binding(get: { option.mine }, set: { chosen in
                        Task { try? await polls.answer(poll.id, option: option.optionId, chosen) }
                    })) {
                        Text("No answer").tag(AnswerKind?.none)
                        Text("Yes").tag(AnswerKind?.some(.yes))
                        Text("Maybe").tag(AnswerKind?.some(.maybe))
                        Text("No").tag(AnswerKind?.some(.no))
                    }
                    .labelsHidden()
                } else if option.mine != nil {
                    Text("You: \(DateOptionRow.title(option.mine))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("\(option.yes) yes, \(option.maybe) maybe, \(option.no) no")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !voters(option, polls).isEmpty {
                Text(voters(option, polls))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Under a poll: how it is answered, when it closes, how many voted.
private struct PollFooter: View {
    let polls: PollsModel
    let poll: ObjectView

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let body = poll.body.poll {
                if body.kind == .choice {
                    Text(body.multi ? "Pick as many as you like." : "Pick one.")
                }
                if let closesAt = body.closesAt {
                    let date = Date(timeIntervalSince1970: Double(closesAt) / 1000).formatted(date: .abbreviated, time: .shortened)
                    Text(polls.isClosed(poll) ? "Closed \(date)." : "Closes \(date).")
                }
            }
            if let tally = polls.tally(of: poll.id) {
                Text(tally.voters == 1 ? "1 member voted." : "\(tally.voters) members voted.")
            }
        }
    }
}

/// The form of a new poll: a choice among texts, or dates.
private struct PollForm: View {
    let polls: PollsModel
    @State private var kind = PollKind.choice
    @State private var question = ""
    @State private var options = ["", ""]
    @State private var slots: [Date] = [PollForm.nextEvening(1), PollForm.nextEvening(2)]
    @State private var multi = false
    @State private var closes = false
    @State private var closesAt = Date().addingTimeInterval(3 * 24 * 3600)
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private static func nextEvening(_ days: Int) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        return day.addingTimeInterval(19 * 3600)
    }

    private var texts: [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind", selection: $kind) {
                        Text("Choice").tag(PollKind.choice)
                        Text("Dates").tag(PollKind.dates)
                    }
                    .pickerStyle(.segmented)
                    TextField("Question", text: $question, axis: .vertical)
                }
                if kind == .choice {
                    Section("Options") {
                        // A row can outlive its place for a moment while
                        // one above it is deleted: the binding checks.
                        ForEach(options.indices, id: \.self) { index in
                            TextField("Option \(index + 1)", text: Binding(
                                get: { index < options.count ? options[index] : "" },
                                set: { if index < options.count { options[index] = $0 } }
                            ))
                        }
                        .onDelete { options.remove(atOffsets: $0) }
                        Button("Add an option", systemImage: "plus") { options.append("") }
                    }
                    Section {
                        Toggle("Several answers", isOn: $multi)
                    }
                } else {
                    Section("Dates") {
                        ForEach(slots.indices, id: \.self) { index in
                            DatePicker("Date \(index + 1)", selection: Binding(
                                get: { index < slots.count ? slots[index] : Date() },
                                set: { if index < slots.count { slots[index] = $0 } }
                            ))
                        }
                        .onDelete { slots.remove(atOffsets: $0) }
                        Button("Add a date", systemImage: "plus") { slots.append((slots.last ?? Date()).addingTimeInterval(24 * 3600)) }
                    }
                }
                Section {
                    Toggle("Closes", isOn: $closes)
                    if closes {
                        DatePicker("On", selection: $closesAt)
                    }
                } footer: {
                    if let problem {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New poll")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task {
                            do {
                                let ask = question.trimmingCharacters(in: .whitespacesAndNewlines)
                                if kind == .choice {
                                    _ = try await polls.createChoicePoll(question: ask, options: texts, multi: multi, closesAt: closes ? closesAt : nil)
                                } else {
                                    _ = try await polls.createDatesPoll(question: ask, slots: slots, closesAt: closes ? closesAt : nil)
                                }
                                dismiss()
                            } catch {
                                problem = polls.lastError
                            }
                        }
                    }
                }
            }
        }
    }
}
