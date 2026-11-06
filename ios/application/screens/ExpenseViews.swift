import DeappjeCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The form of an expense, new or existing: what, how much, who paid, who
/// shares it and how. Whether it holds together is the core's to say; its
/// sentence is shown and the form stays open.
struct ExpenseForm: View {
    let money: MoneyModel
    let poolId: Uuid
    let existing: ObjectView?
    @State private var description: String
    @State private var amount: String
    @State private var currency: String
    @State private var paidBy: Uuid
    @State private var date: Date
    @State private var kind: ExpenseKind
    @State private var split: Split
    /// Who shares it; the text is a weight or an exact amount as typed.
    @State private var included: Set<Uuid>
    @State private var shares: [Uuid: String]
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(money: MoneyModel, poolId: Uuid, kind: ExpenseKind, existing: ObjectView?) {
        self.money = money
        self.poolId = poolId
        self.existing = existing
        let draft = existing?.body.expense.map(ExpenseDraft.init) ?? ExpenseDraft(paidBy: money.userId, participants: money.members.map { Participant(userId: $0.userId, share: 0) }, kind: kind)
        _description = State(initialValue: draft.description)
        _amount = State(initialValue: existing == nil ? "" : MoneyText.plain(draft.amount, draft.currency))
        _currency = State(initialValue: draft.currency)
        _paidBy = State(initialValue: draft.paidBy)
        _date = State(initialValue: draft.date)
        _kind = State(initialValue: draft.kind)
        _split = State(initialValue: draft.split)
        _included = State(initialValue: Set(draft.participants.map(\.userId)))
        var typed: [Uuid: String] = [:]
        for participant in draft.participants {
            switch draft.split {
            case .equal: break
            case .weights: typed[participant.userId] = String(participant.share)
            case .exact: typed[participant.userId] = MoneyText.plain(participant.share, draft.currency)
            }
        }
        _shares = State(initialValue: typed)
    }

    /// The members, and anyone the expense already names who has left.
    private var people: [Uuid] {
        var ids = money.members.map(\.userId)
        for id in included.sorted() where !ids.contains(id) {
            ids.append(id)
        }
        if !ids.contains(paidBy) {
            ids.append(paidBy)
        }
        return ids
    }

    /// The form as a draft, or what it lacks to be one.
    private func read() -> Result<ExpenseDraft, FormProblem> {
        guard let minor = MoneyText.minorUnits(amount, currency) else { return .failure(FormProblem("That is not an amount.")) }
        var participants: [Participant] = []
        for id in people where included.contains(id) {
            switch kind == .ticket ? Split.equal : split {
            case .equal:
                participants.append(Participant(userId: id, share: 0))
            case .weights:
                participants.append(Participant(userId: id, share: Int64(shares[id] ?? "") ?? 1))
            case .exact:
                guard let share = MoneyText.minorUnits(shares[id] ?? "", currency) else { return .failure(FormProblem("Give \(money.name(of: id, inSentence: true)) an amount.")) }
                participants.append(Participant(userId: id, share: share))
            }
        }
        return .success(ExpenseDraft(description: description, amount: minor, currency: currency, paidBy: paidBy, participants: participants, split: split, kind: kind, date: date))
    }

    private func draft() -> ExpenseDraft? {
        switch read() {
        case let .success(draft):
            return draft
        case let .failure(why):
            problem = why.message
            return nil
        }
    }

    /// The shares of the form as it stands.
    private func preview() -> [ExpenseShare] {
        guard case let .success(draft) = read() else { return [] }
        return money.shares(of: draft)
    }

    /// What it was, how much, who paid, when.
    private var whatSection: some View {
        Section {
            TextField(kind == .ticket ? "What the tickets are for" : "What it was for", text: $description)
            TextField("Amount", text: $amount)
                .keyboardType(.decimalPad)
            TextField("Currency", text: $currency)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Picker("Paid by", selection: $paidBy) {
                ForEach(people, id: \.self) { id in
                    Text(money.name(of: id)).tag(id)
                }
            }
            DatePicker("On", selection: $date, displayedComponents: .date)
        }
    }

    /// One participant: in or out, and with a weight or an amount where
    /// the split asks for one.
    private func participantRow(_ id: Uuid) -> some View {
        HStack {
            Toggle(money.name(of: id), isOn: Binding(
                get: { included.contains(id) },
                set: { on in
                    if on { included.insert(id) } else { included.remove(id) }
                }
            ))
            if included.contains(id), kind != .ticket, split != .equal {
                TextField(split == .weights ? "1" : "Amount", text: Binding(get: { shares[id] ?? "" }, set: { shares[id] = $0 }))
                    .keyboardType(split == .weights ? .numberPad : .decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .accessibilityLabel(split == .weights ? "Weight of \(money.name(of: id))" : "Amount of \(money.name(of: id))")
            }
        }
    }

    /// Who shares it, and how.
    private var sharedBySection: some View {
        Section {
            if kind == .ticket {
                Text("Tickets are split equally, one share each.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Split", selection: $split) {
                    Text("Equally").tag(Split.equal)
                    Text("By weights").tag(Split.weights)
                    Text("By exact amounts").tag(Split.exact)
                }
            }
            ForEach(people, id: \.self) { id in
                participantRow(id)
            }
        } header: {
            Text("Shared by")
        } footer: {
            if let problem {
                Text(problem)
                    .foregroundStyle(.red)
            }
        }
    }

    /// What each would bear, as the core splits the form as it stands;
    /// nothing while it does not hold together.
    @ViewBuilder private var previewSection: some View {
        let split = preview()
        if !split.isEmpty {
            Section("Each bears") {
                ForEach(split, id: \.userId) { share in
                    LabeledContent(money.name(of: share.userId), value: MoneyText.format(share.amount, currency))
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                whatSection
                sharedBySection
                previewSection
            }
            .navigationTitle(existing == nil ? (kind == .ticket ? "Tickets" : "Expense") : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let draft = draft() else { return }
                        Task {
                            do {
                                if let existing {
                                    try await money.updateExpense(existing.id, draft)
                                } else {
                                    _ = try await money.addExpense(to: poolId, draft)
                                }
                                dismiss()
                            } catch {
                                problem = money.lastError
                            }
                        }
                    }
                }
            }
        }
    }
}

/// One expense as it was entered: the amount, who paid, the split and
/// what each participant was given in it; for tickets, the shares.
public struct ExpenseDetailView: View {
    @Bindable var money: MoneyModel
    let expenseId: Uuid
    @State private var editing = false
    @State private var addingShare = false
    @Environment(\.dismiss) private var dismiss

    public init(money: MoneyModel, expenseId: Uuid) {
        self.money = money
        self.expenseId = expenseId
    }

    private var expense: ObjectView? {
        money.snapshot[expenseId]
    }

    public var body: some View {
        List {
            if let expense, let body = expense.body.expense {
                Section {
                    LabeledContent("Amount", value: MoneyText.format(body.amount, body.currency))
                    LabeledContent("Paid by", value: money.name(of: body.paidBy))
                    LabeledContent("On", value: dayText(body.date))
                    LabeledContent("Added by", value: money.authorName(expense))
                }
                Section(splitTitle(body.split)) {
                    // What each bears is the core's split of the expense;
                    // a weight is shown beside it as it was entered.
                    let shares = money.expenseShares[expenseId] ?? []
                    ForEach(body.participants, id: \.userId) { participant in
                        LabeledContent {
                            if let share = shares.first(where: { $0.userId == participant.userId }) {
                                Text(MoneyText.format(share.amount, body.currency))
                                    .monospacedDigit()
                            }
                        } label: {
                            Text(body.split == .weights ? "\(money.name(of: participant.userId)), weight \(participant.share)" : money.name(of: participant.userId))
                        }
                    }
                }
                if body.kind == .ticket {
                    Section {
                        ForEach(money.shares(of: expenseId), id: \.id) { share in
                            TicketShareRow(money: money, share: share)
                        }
                        if money.context.canWrite {
                            Button("Add a ticket", systemImage: "plus") { addingShare = true }
                        }
                    } header: {
                        Text("Tickets")
                    } footer: {
                        Text("One ticket per person, each with its file. This phone keeps its own copy of the tickets you hold.")
                    }
                }
                ErrorBanner(message: money.lastError)
            }
        }
        .navigationTitle(expense?.body.expense?.description ?? "Expense")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: expense?.seq) {
            await money.loadMembers()
            await money.loadShares(of: expenseId)
            await money.pinOwnTickets()
        }
        .toolbar {
            if let expense, money.canEdit(expense) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Edit", systemImage: "pencil") { editing = true }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task {
                                try? await money.delete(expenseId)
                                dismiss()
                            }
                        }
                    } label: {
                        Label("Expense", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $editing) {
            if let expense, let pool = expense.parentId {
                ExpenseForm(money: money, poolId: pool, kind: expense.body.expense?.kind ?? .expense, existing: expense)
            }
        }
        .sheet(isPresented: $addingShare) {
            HolderSheet(money: money, title: "Ticket for") { holder, name in
                _ = try? await money.addShare(to: expenseId, holder: holder, name: name)
            }
        }
    }
}

/// One ticket: who holds it, where it stands, and its file.
private struct TicketShareRow: View {
    let money: MoneyModel
    let share: ObjectView
    @State private var importing = false
    @State private var transferring = false
    @State private var opened: URL?
    @State private var busy = false

    private var status: ShareStatus {
        share.body.ticketShare?.status ?? .held
    }

    private static func title(_ status: ShareStatus) -> String {
        switch status {
        case .held: "Held"
        case .offered: "Offered"
        case .used: "Used"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(money.holder(of: share))
                Spacer()
                Text(TicketShareRow.title(status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                if share.body.ticketShare?.file != nil {
                    Button("Open the ticket", systemImage: "doc.viewfinder") {
                        Task { await open() }
                    }
                    if money.isPinned(share) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Kept on this phone")
                    }
                } else if money.context.canWrite {
                    Button("Add the file", systemImage: "doc.badge.plus") { importing = true }
                }
                if busy {
                    ProgressView()
                }
                Spacer()
                if money.context.canWrite {
                    Menu {
                        Picker("Status", selection: Binding(get: { status }, set: { chosen in
                            Task { try? await money.setStatus(of: share.id, chosen) }
                        })) {
                            Text("Held").tag(ShareStatus.held)
                            Text("Offered").tag(ShareStatus.offered)
                            Text("Used").tag(ShareStatus.used)
                        }
                        Button("Hand to someone else", systemImage: "person.2") { transferring = true }
                        if share.body.ticketShare?.file != nil {
                            Button("Replace the file", systemImage: "doc.badge.plus") { importing = true }
                        }
                        Button("Delete ticket", systemImage: "trash", role: .destructive) {
                            Task { try? await money.delete(share.id) }
                        }
                    } label: {
                        Label("Ticket of \(money.holder(of: share))", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .font(.callout)
            .buttonStyle(.borderless)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .data]) { result in
            guard case let .success(url) = result else { return }
            Task {
                busy = true
                let scoped = url.startAccessingSecurityScopedResource()
                let bytes = try? Data(contentsOf: url)
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
                if let bytes {
                    // The file's own name and kind go with it, so the phone
                    // that opens it knows what it is.
                    let kind = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    try? await money.attachFile(to: share.id, TicketFile(bytes: bytes, name: url.lastPathComponent, mediaType: kind))
                }
                busy = false
            }
        }
        .sheet(isPresented: $transferring) {
            HolderSheet(money: money, title: "Hand to") { holder, name in
                try? await money.transfer(share.id, to: holder, name: name)
            }
        }
        .quickLookPreview($opened)
        .onChange(of: opened) { before, now in
            // The decrypted copy lives only while it is looked at.
            if let before, now == nil {
                try? FileManager.default.removeItem(at: before.deletingLastPathComponent())
            }
        }
    }

    /// Fetches the file through the core and shows it.
    private func open() async {
        busy = true
        defer { busy = false }
        let bytes: Data
        do {
            guard let fetched = try await money.file(of: share.id) else { return }
            bytes = fetched
        } catch let gone as FileGone {
            money.lastError = gone.text
            return
        } catch {
            money.lastError = "The ticket's file could not be fetched."
            return
        }
        guard let reference = share.body.ticketShare?.file else { return }
        // Under the name and kind its reference carries, in a folder of
        // its own so two tickets of one name do not collide.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ticket-\(share.id)", isDirectory: true)
        let url = folder.appendingPathComponent(TicketFile.openingName(for: reference, fallback: "ticket"))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            opened = url
        } catch {
            money.lastError = "The ticket's file could not be opened."
        }
    }
}

/// Who holds a ticket: a member, or someone who is not in the app, by name.
private struct HolderSheet: View {
    let money: MoneyModel
    let title: String
    let choose: (Uuid?, String) async -> Void
    @State private var holder: Uuid?
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Member", selection: $holder) {
                    Text("Someone else").tag(Uuid?.none)
                    ForEach(money.members, id: \.userId) { member in
                        Text(money.name(of: member.userId)).tag(Uuid?.some(member.userId))
                    }
                }
                if holder == nil {
                    TextField("Their name", text: $name)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await choose(holder, holder == nil ? name.trimmingCharacters(in: .whitespacesAndNewlines) : "")
                            dismiss()
                        }
                    }
                    .disabled(holder == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if holder == nil, name.isEmpty {
                    holder = money.userId
                }
            }
        }
    }
}
