import DeappjeCore
import Foundation
import Observation
import UniformTypeIdentifiers

/// An expense as its form holds it. Whether it holds together (a positive
/// amount, exact shares that sum to it, weights above zero) is the core's
/// to say: the form shows the core's sentence.
public struct ExpenseDraft: Equatable, Sendable {
    public var description = ""
    /// In minor units of the currency.
    public var amount: Int64 = 0
    public var currency = "EUR"
    public var paidBy: Uuid
    /// Who shares it, each with a weight or an exact amount in minor units
    /// where the split asks for one.
    public var participants: [Participant] = []
    public var split = Split.equal
    public var kind = ExpenseKind.expense
    public var date = Date()

    public init(description: String = "", amount: Int64 = 0, currency: String = "EUR", paidBy: Uuid, participants: [Participant] = [], split: Split = .equal, kind: ExpenseKind = .expense, date: Date = Date()) {
        self.description = description
        self.amount = amount
        self.currency = currency
        self.paidBy = paidBy
        self.participants = participants
        self.split = split
        self.kind = kind
        self.date = date
    }

    public init(_ expense: Expense) {
        self.init(
            description: expense.description, amount: expense.amount, currency: expense.currency, paidBy: expense.paidBy, participants: expense.participants,
            split: expense.split, kind: expense.kind, date: Date(timeIntervalSince1970: Double(expense.date) / 1000)
        )
    }
}

/// One group's money: the pools in the core's order (the general pool,
/// the open ones, the ones put away), and in each its expenses and
/// settlements. What anyone bears of an expense, what anyone is owed, who
/// would pay whom to settle and whether a pool may be put away are the
/// core's (`poolBalances`, `expenseShares`, `splitExpense`): the model
/// shows them and writes what the person does about them.
@MainActor
@Observable
public final class MoneyModel: SectionModel {
    /// Pools, expenses, settlements and ticket shares.
    public override var kinds: [ObjectKind] {
        [.expensePool, .expense, .settlement, .ticketShare]
    }

    /// The calendar an expense's day is a day of.
    public var calendar = Calendar.current

    /// The general pool's id: every group has the one.
    public var generalPoolId: Uuid {
        core.generalPoolId(groupId: groupId)
    }

    /// Every pool with its balances, as the core answered them: the
    /// general pool first, then the open pools, then the ones put away.
    public private(set) var balances: [PoolBalances] = []
    /// What each participant bears of the expenses looked at, as the core
    /// splits them.
    public private(set) var expenseShares: [Uuid: [ExpenseShare]] = [:]

    /// Reads the group, then its pools' balances out of the core.
    public override func load() async {
        await super.load()
        balances = await core.poolBalances(groupId: groupId)
        var shares: [Uuid: [ExpenseShare]] = [:]
        for expense in expenseShares.keys where snapshot[expense] != nil {
            shares[expense] = await core.expenseShares(groupId: groupId, expenseId: expense)
        }
        expenseShares = shares
    }

    /// The pools in the core's order.
    public var pools: [ObjectView] {
        balances.compactMap { snapshot[$0.poolId] }
    }

    /// One pool's balances.
    public func balances(of pool: Uuid) -> PoolBalances? {
        balances.first { $0.poolId == pool }
    }

    /// Whether the screen offers to put a pool away: when the core says
    /// it may be, which it never says of the general pool.
    public func canArchive(_ pool: Uuid) -> Bool {
        context.canWrite && (balances(of: pool)?.archivable ?? false)
    }

    /// What the signed-in member is owed in a pool, per currency
    /// (negative: what they owe), as the core counts it.
    public func myNet(in pool: Uuid) -> [(currency: String, net: Int64)] {
        (balances(of: pool)?.currencies ?? []).compactMap { currency in
            currency.balances.first { $0.userId == userId }.map { (currency.currency, $0.net) }
        }
    }

    /// Reads what each participant bears of an expense out of the core.
    public func loadShares(of expense: Uuid) async {
        expenseShares[expense] = await core.expenseShares(groupId: groupId, expenseId: expense)
    }

    /// What each participant would bear of an expense that is still a
    /// form, as the core splits it; none while the form does not hold
    /// together.
    public func shares(of draft: ExpenseDraft) -> [ExpenseShare] {
        splitExpense(expense: expense(from: draft))
    }

    /// Writes down one of the payments the core proposes to settle a pool,
    /// as made today.
    @discardableResult
    public func record(_ transfer: Transfer, in pool: Uuid, currency: String, date: Date = Date()) async throws -> Uuid {
        try await addSettlement(to: pool, from: transfer.from, to: transfer.to, amount: transfer.amount, currency: currency, date: date)
    }

    /// The pool's title.
    public static func title(of pool: ObjectView) -> String {
        pool.body.expensePool?.title ?? ""
    }

    /// The group's general pool, made by the first device that needs it so
    /// every expense has a pool: the core writes it once, under the title
    /// every shell gives it, and leaves one that exists as it is
    /// (`ensureGeneralPool`). A viewer makes none.
    public func ensureGeneralPool() async throws {
        await load()
        guard snapshot[generalPoolId] == nil, context.canWrite else { return }
        try await write { _ = try await core.ensureGeneralPool(groupId: groupId) }
    }

    /// A pool of its own: a trip, the monthly dinners.
    @discardableResult
    public func createPool(title: String) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .expensePool(ExpensePool(title: title, archived: false))) }
    }

    private func change(pool: Uuid, _ change: (inout ExpensePool) -> Void) async throws {
        guard var body = snapshot[pool]?.body.expensePool else { return }
        change(&body)
        try await write { try await core.editObject(groupId: groupId, id: pool, body: .expensePool(body)) }
    }

    /// A new title for a pool.
    public func rename(_ pool: Uuid, title: String) async throws {
        try await change(pool: pool) { $0.title = title }
    }

    /// Puts a pool away, or takes it back out.
    public func setArchived(_ pool: Uuid, _ archived: Bool) async throws {
        try await change(pool: pool) { $0.archived = archived }
    }

    private func byDay(_ a: (Int64, ObjectView), _ b: (Int64, ObjectView)) -> Bool {
        (a.0, a.1.authoredAtMs, a.1.id) > (b.0, b.1.authoredAtMs, b.1.id)
    }

    /// A pool's expenses, the latest day first.
    public func expenses(in pool: Uuid) -> [ObjectView] {
        snapshot.children(of: pool, .expense).map { ($0.body.expense?.date ?? 0, $0) }.sorted(by: byDay).map(\.1)
    }

    /// A pool's settlements, the latest day first.
    public func settlements(in pool: Uuid) -> [ObjectView] {
        snapshot.children(of: pool, .settlement).map { ($0.body.settlement?.date ?? 0, $0) }.sorted(by: byDay).map(\.1)
    }

    /// A day as the core keeps it: its midnight in UTC.
    public func day(_ date: Date) -> Int64 {
        Days.utcMidnight(of: date, in: calendar)
    }

    private func expense(from draft: ExpenseDraft) -> Expense {
        // An equal split carries no shares; a ticket is an equal split.
        let split = draft.kind == .ticket ? Split.equal : draft.split
        let participants = split == .equal ? draft.participants.map { Participant(userId: $0.userId, share: 0) } : draft.participants
        return Expense(
            amount: draft.amount, currency: draft.currency, paidBy: draft.paidBy, participants: participants, split: split, kind: draft.kind,
            description: draft.description.trimmingCharacters(in: .whitespacesAndNewlines), date: day(draft.date)
        )
    }

    /// An expense in a pool, from its form.
    @discardableResult
    public func addExpense(to pool: Uuid, _ draft: ExpenseDraft) async throws -> Uuid {
        let body = expense(from: draft)
        return try await write { try await core.createObject(groupId: groupId, parentId: pool, body: .expense(body)) }
    }

    /// An expense changed through its form.
    public func updateExpense(_ id: Uuid, _ draft: ExpenseDraft) async throws {
        let body = expense(from: draft)
        try await write { try await core.editObject(groupId: groupId, id: id, body: .expense(body)) }
    }

    /// A payment made outside the app, written down: money never moves here.
    @discardableResult
    public func addSettlement(to pool: Uuid, from: Uuid, to: Uuid, amount: Int64, currency: String = "EUR", date: Date = Date()) async throws -> Uuid {
        let body = Settlement(from: from, to: to, amount: amount, currency: currency, date: day(date))
        return try await write { try await core.createObject(groupId: groupId, parentId: pool, body: .settlement(body)) }
    }

    /// Whether the screen offers an edit of an object of a pool. A
    /// settlement is never edited: undoing one is deleting it and writing
    /// another.
    public func canEdit(_ object: ObjectView) -> Bool {
        context.canWrite && object.kind != .settlement
    }

    // MARK: Tickets

    /// The ticket shares of a ticket expense, oldest first.
    public func shares(of expense: Uuid) -> [ObjectView] {
        snapshot.children(of: expense, .ticketShare)
    }

    /// A share of a ticket expense: for a member, or by name for someone
    /// who is not in the app; with its ticket file when there is one.
    @discardableResult
    public func addShare(to expense: Uuid, holder: Uuid?, name: String = "", file: TicketFile? = nil) async throws -> Uuid {
        try await write {
            var share = TicketShare(holderUserId: holder, holderName: name, status: .held, file: nil)
            let id = try await core.createObject(groupId: groupId, parentId: expense, body: .ticketShare(share))
            if let file {
                do {
                    share.file = try await reference(to: file, for: id)
                    try await core.editObject(groupId: groupId, id: id, body: .ticketShare(share))
                } catch {
                    try? await core.deleteObject(groupId: groupId, id: id)
                    throw error
                }
            }
            return id
        }
    }

    /// Hands a ticket's file to the core for the share's `file` slot (with
    /// or without a network; the next sync uploads it) and answers its
    /// reference, carrying what the file is called and what kind it is.
    private func reference(to file: TicketFile, for share: Uuid) async throws -> FileRef {
        var reference = try await core.attachFile(groupId: groupId, objectId: share, slot: "file", bytes: file.bytes)
        reference.name = file.name
        reference.mediaType = file.mediaType
        return reference
    }

    private func change(share: Uuid, _ change: (inout TicketShare) -> Void) async throws {
        guard var body = snapshot[share]?.body.ticketShare else { return }
        change(&body)
        try await write { try await core.editObject(groupId: groupId, id: share, body: .ticketShare(body)) }
    }

    /// Where a share stands: held, offered, used.
    public func setStatus(of share: Uuid, _ status: ShareStatus) async throws {
        try await change(share: share) { $0.status = status }
    }

    /// Hands a share to someone else: a member, or a name. When the one
    /// who held it took part in the expense and the member who gets it did
    /// not, that participant of the expense is swapped as well: the ticket
    /// and what is owed for it go together.
    public func transfer(_ share: Uuid, to holder: Uuid?, name: String = "") async throws {
        guard let object = snapshot[share], var body = object.body.ticketShare else { return }
        let before = body.holderUserId
        body.holderUserId = holder
        body.holderName = name
        body.status = .held
        var swapped: (Uuid, Expense)?
        if let before, let holder, before != holder, let expenseId = object.parentId, var expense = snapshot[expenseId]?.body.expense,
            let place = expense.participants.firstIndex(where: { $0.userId == before }), !expense.participants.contains(where: { $0.userId == holder })
        {
            expense.participants[place].userId = holder
            swapped = (expenseId, expense)
        }
        try await write {
            try await core.editObject(groupId: groupId, id: share, body: .ticketShare(body))
            if let (expenseId, expense) = swapped {
                try await core.editObject(groupId: groupId, id: expenseId, body: .expense(expense))
            }
        }
    }

    /// Puts the ticket's file into a share, through the core.
    public func attachFile(to share: Uuid, _ file: TicketFile) async throws {
        guard var body = snapshot[share]?.body.ticketShare else { return }
        try await write {
            body.file = try await reference(to: file, for: share)
            try await core.editObject(groupId: groupId, id: share, body: .ticketShare(body))
        }
    }

    /// The name a share's ticket is kept under on this device: the group,
    /// the share and the start of the file's hash, so a file that was
    /// replaced is fetched again.
    private func pinName(_ share: Uuid, _ file: FileRef) -> String {
        MoneyModel.pinName(group: groupId, share: share, file: file)
    }

    /// The name a ticket is kept under among the pinned files.
    static func pinName(group: Uuid, share: Uuid, file: FileRef) -> String {
        "\(group)/\(share)/\(file.sha256.prefix(8).map { String(format: "%02x", $0) }.joined())"
    }

    /// Whether this device keeps its own copy of a share's ticket.
    public func isPinned(_ share: ObjectView) -> Bool {
        guard let file = share.body.ticketShare?.file else { return false }
        return context.pinned.get(key: pinName(share.id, file)) != nil
    }

    /// Fetches and keeps the ticket of every share the signed-in member
    /// holds, so the gate needs no network and the bucket's expiry takes
    /// nothing from them; lets go of what is no longer theirs.
    public func pinOwnTickets() async {
        var mine: Set<String> = []
        for share in snapshot.all(.ticketShare) {
            guard let body = share.body.ticketShare, body.holderUserId == userId, let file = body.file else { continue }
            let name = pinName(share.id, file)
            mine.insert(name)
            // A ticket the server let go before this phone fetched it is
            // asked of the group's other devices (`download`).
            if context.pinned.get(key: name) == nil, let bytes = try? await download(file, of: share.id) {
                context.pinned.put(key: name, value: bytes)
            }
        }
        for name in context.pinned.keys(prefix: "\(groupId)/") where !mine.contains(name) {
            context.pinned.delete(key: name)
        }
    }

    /// The ticket's file: this device's own copy when it keeps one,
    /// otherwise fetched and decrypted by the core. `FileGone` when the
    /// server no longer keeps it.
    public func file(of share: Uuid) async throws -> Data? {
        guard let file = snapshot[share]?.body.ticketShare?.file else { return nil }
        if let kept = context.pinned.get(key: pinName(share, file)) {
            return kept
        }
        return try await download(file, of: share)
    }

    /// Who holds a share: the member's name, or the name written down.
    public func holder(of share: ObjectView) -> String {
        guard let body = share.body.ticketShare else { return "" }
        return body.holderUserId.map { name(of: $0) } ?? body.holderName
    }
}

/// A ticket's file as it was picked: its bytes, what it is called, what
/// kind it is.
public struct TicketFile: Equatable, Sendable {
    public let bytes: Data
    /// The file's name, without any folder.
    public let name: String
    /// Its media type (`application/pdf`).
    public let mediaType: String

    public init(bytes: Data, name: String, mediaType: String) {
        self.bytes = bytes
        self.name = (name as NSString).lastPathComponent
        self.mediaType = mediaType
    }

    /// The name a copy of a referenced file is opened under, so the
    /// system knows how to show it: the reference's own name, or one
    /// made from its media type where it has none.
    public static func openingName(for reference: FileRef, fallback: String) -> String {
        let name = (reference.name as NSString).lastPathComponent
        if !name.isEmpty, name != "/", name != "." { return name }
        if let ext = UTType(mimeType: reference.mediaType)?.preferredFilenameExtension { return "\(fallback).\(ext)" }
        return fallback
    }
}

/// Amounts as a person reads and types them. The core keeps minor units.
public enum MoneyText {
    /// How many digits follow the decimal separator in a currency.
    public static func fractionDigits(_ currency: String) -> Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.maximumFractionDigits
    }

    /// An amount in minor units, written with its currency.
    public static func format(_ minor: Int64, _ currency: String, locale: Locale = .current) -> String {
        let digits = fractionDigits(currency)
        let amount = Decimal(minor) / pow(10, digits)
        return amount.formatted(.currency(code: currency).locale(locale))
    }

    /// What a person typed, as minor units; nil when it is no amount.
    ///
    /// A point and a comma are both read as the decimal separator where
    /// only one of them can be meant: "12.50" is twelve and a half on a
    /// phone that writes "12,50" too, not twelve hundred and fifty, which
    /// is what the phone's own number rules would make of it. Only where
    /// the text can be read both ways ("1.234") do the phone's rules decide.
    public static func minorUnits(_ text: String, _ currency: String, locale: Locale = .current) -> Int64? {
        let typed = text.filter { !$0.isWhitespace && $0 != "\u{00A0}" && $0 != "\u{202F}" && $0 != "'" }
        guard let first = typed.first, first.isNumber, typed.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == ",") }) else { return nil }
        let (lastPoint, lastComma) = (typed.lastIndex(of: "."), typed.lastIndex(of: ","))
        let decimal: String.Index?
        switch (lastPoint, lastComma) {
        case (nil, nil):
            decimal = nil
        case let (point?, comma?):
            // Both: the later one is the decimal separator, the other groups.
            decimal = max(point, comma)
        case let (only?, nil), let (nil, only?):
            let separator = typed[only]
            let after = typed.distance(from: only, to: typed.endIndex) - 1
            if typed.filter({ $0 == separator }).count > 1 {
                decimal = nil
            } else if after == 3 {
                decimal = String(separator) == (locale.decimalSeparator ?? ".") ? only : nil
            } else {
                decimal = only
            }
        }
        let whole = (decimal.map { typed[..<$0] } ?? typed[...]).filter(\.isNumber)
        let fraction = decimal.map { typed[typed.index(after: $0)...].filter(\.isNumber) } ?? ""
        guard !whole.isEmpty, let amount = Decimal(string: fraction.isEmpty ? whole : "\(whole).\(fraction)", locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var scaled = amount * pow(10, fractionDigits(currency))
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    /// An amount in minor units as a person would type it, without the
    /// currency: what a form's field starts from.
    public static func plain(_ minor: Int64, _ currency: String, locale: Locale = .current) -> String {
        let digits = fractionDigits(currency)
        let amount = Decimal(minor) / pow(10, digits)
        return amount.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(locale))
    }
}
