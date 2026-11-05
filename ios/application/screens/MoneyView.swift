import DeappjeCore
import SwiftUI

/// A group's expense pools, the general pool first.
struct MoneyView: View {
    @Bindable var money: MoneyModel
    @State private var creating = false

    var body: some View {
        List {
            if money.pools.isEmpty {
                Text("No pools yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(money.pools, id: \.id) { pool in
                NavigationLink {
                    PoolView(money: money, poolId: pool.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MoneyModel.title(of: pool))
                        if pool.body.expensePool?.archived == true {
                            Text("Put away")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .refreshable { await money.settle() }
        .task {
            // The general pool is made by the first device that needs it.
            try? await money.ensureGeneralPool()
            await money.loadMembers()
        }
        .toolbar {
            if money.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New pool", systemImage: "plus") { creating = true }
                }
            }
        }
        .sheet(isPresented: $creating) {
            TextSheet(title: "New pool", prompt: "Title, like a trip", action: "Create", prose: true) { title in
                _ = try? await money.createPool(title: title)
            }
        }
    }
}

/// One pool: its expenses and its settlements as they were entered.
public struct PoolView: View {
    @Bindable var money: MoneyModel
    let poolId: Uuid
    @State private var addingExpense: ExpenseKind?
    @State private var settling = false
    @State private var renaming = false
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    public init(money: MoneyModel, poolId: Uuid) {
        self.money = money
        self.poolId = poolId
    }

    private var pool: ObjectView? {
        money.snapshot[poolId]
    }

    public var body: some View {
        List {
            Section("Expenses") {
                if money.expenses(in: poolId).isEmpty {
                    Text("No expenses yet")
                        .foregroundStyle(.secondary)
                }
                ForEach(money.expenses(in: poolId), id: \.id) { expense in
                    NavigationLink {
                        ExpenseDetailView(money: money, expenseId: expense.id)
                    } label: {
                        ExpenseRow(money: money, expense: expense)
                    }
                }
            }
            Section {
                if money.settlements(in: poolId).isEmpty {
                    Text("No settlements yet")
                        .foregroundStyle(.secondary)
                }
                ForEach(money.settlements(in: poolId), id: \.id) { settlement in
                    SettlementRow(money: money, settlement: settlement)
                        .swipeActions {
                            if money.context.canWrite {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    Task { try? await money.delete(settlement.id) }
                                }
                            }
                        }
                }
            } header: {
                Text("Settlements")
            } footer: {
                Text("A settlement writes down a payment made outside the app. It is never changed: to undo one, delete it.")
            }
            ErrorBanner(message: money.lastError)
        }
        .navigationTitle(pool.map(MoneyModel.title(of:)) ?? "Pool")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await money.settle() }
        .task { await money.loadMembers() }
        .toolbar {
            if money.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Add an expense", systemImage: "plus") { addingExpense = .expense }
                        Button("Add tickets", systemImage: "ticket") { addingExpense = .ticket }
                        Button("Add a settlement", systemImage: "arrow.left.arrow.right") { settling = true }
                        Divider()
                        Button("Rename", systemImage: "pencil") { renaming = true }
                        if pool?.body.expensePool?.archived == true {
                            Button("Take back out", systemImage: "tray.and.arrow.up") {
                                Task { try? await money.setArchived(poolId, false) }
                            }
                        } else {
                            Button("Put away", systemImage: "archivebox") {
                                Task { try? await money.setArchived(poolId, true) }
                            }
                        }
                        if poolId != money.generalPoolId {
                            Button("Delete pool", systemImage: "trash", role: .destructive) { deleting = true }
                        }
                    } label: {
                        Label("Pool", systemImage: "plus.circle")
                    }
                }
            }
        }
        .sheet(item: $addingExpense) { kind in
            ExpenseForm(money: money, poolId: poolId, kind: kind, existing: nil)
        }
        .sheet(isPresented: $settling) {
            SettlementForm(money: money, poolId: poolId)
        }
        .sheet(isPresented: $renaming) {
            EditTextSheet(title: "Rename pool", prompt: "Title", text: pool.map(MoneyModel.title(of:)) ?? "") { title in
                try? await money.rename(poolId, title: title)
            }
        }
        .confirmationDialog("Delete this pool with its expenses and settlements?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete pool", role: .destructive) {
                Task {
                    try? await money.delete(poolId)
                    dismiss()
                }
            }
        }
    }
}

extension ExpenseKind: @retroactive Identifiable {
    public var id: UInt32 { rawValue }
}

/// A day the core keeps as a UTC midnight, as a date to read.
func dayText(_ ms: Int64) -> String {
    var style = Date.FormatStyle.dateTime.day().month().year()
    style.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return Date(timeIntervalSince1970: Double(ms) / 1000).formatted(style)
}

/// What a split is called.
func splitTitle(_ split: Split) -> String {
    switch split {
    case .equal: "Split equally"
    case .weights: "Split by weights"
    case .exact: "Split by exact amounts"
    }
}

/// One expense in a pool's list.
private struct ExpenseRow: View {
    let money: MoneyModel
    let expense: ObjectView

    var body: some View {
        if let body = expense.body.expense {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    if body.kind == .ticket {
                        Image(systemName: "ticket")
                            .accessibilityLabel("Tickets")
                    }
                    Text(body.description.isEmpty ? "Expense" : body.description)
                    Spacer()
                    Text(MoneyText.format(body.amount, body.currency))
                        .monospacedDigit()
                }
                Text("Paid by \(money.name(of: body.paidBy, inSentence: true)) on \(dayText(body.date)). \(splitTitle(body.split)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// One settlement in a pool's list.
private struct SettlementRow: View {
    let money: MoneyModel
    let settlement: ObjectView

    var body: some View {
        if let body = settlement.body.settlement {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(money.name(of: body.from)) paid \(money.name(of: body.to, inSentence: true))")
                    Spacer()
                    Text(MoneyText.format(body.amount, body.currency))
                        .monospacedDigit()
                }
                Text(dayText(body.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The form of a settlement: who paid whom, how much, when.
private struct SettlementForm: View {
    let money: MoneyModel
    let poolId: Uuid
    @State private var from: Uuid
    @State private var to: Uuid
    @State private var amount = ""
    @State private var currency = "EUR"
    @State private var date = Date()
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(money: MoneyModel, poolId: Uuid) {
        self.money = money
        self.poolId = poolId
        _from = State(initialValue: money.userId)
        _to = State(initialValue: money.members.first { $0.userId != money.userId }?.userId ?? money.userId)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("From", selection: $from) {
                    ForEach(money.members, id: \.userId) { member in
                        Text(money.name(of: member.userId)).tag(member.userId)
                    }
                }
                Picker("To", selection: $to) {
                    ForEach(money.members, id: \.userId) { member in
                        Text(money.name(of: member.userId)).tag(member.userId)
                    }
                }
                Section {
                    TextField("Amount", text: $amount)
                        .keyboardType(.decimalPad)
                    TextField("Currency", text: $currency)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    DatePicker("Paid on", selection: $date, displayedComponents: .date)
                } footer: {
                    if let problem {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Settlement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let minor = MoneyText.minorUnits(amount, currency) else {
                            problem = "That is not an amount."
                            return
                        }
                        Task {
                            do {
                                _ = try await money.addSettlement(to: poolId, from: from, to: to, amount: minor, currency: currency, date: date)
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
