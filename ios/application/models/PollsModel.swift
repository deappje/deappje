import DeappjeCore
import Foundation
import Observation

/// One group's polls: a choice among options, or dates (every option a
/// slot). A member has one vote per poll and changes it. Who leads and by
/// how much is the core's tally and is not shown until it exists.
@MainActor
@Observable
public final class PollsModel: SectionModel {
    /// The polls, newest first.
    public var polls: [ObjectView] {
        snapshot.all(.poll).sorted(by: GroupSnapshot.newestFirst)
    }

    /// A poll's options in `pos` order.
    public func options(of poll: ObjectView) -> [PollOption] {
        (poll.body.poll?.options ?? []).sorted { ($0.pos, $0.id) < ($1.pos, $1.id) }
    }

    /// The votes under a poll, one per member who voted.
    public func votes(on poll: Uuid) -> [ObjectView] {
        snapshot.children(of: poll, .vote)
    }

    /// The signed-in member's vote on a poll, if they voted.
    public func myVote(on poll: Uuid) -> ObjectView? {
        votes(on: poll).first { $0.author == userId }
    }

    /// The signed-in member's answer on one option; nil when they gave none.
    public func myAnswer(on poll: Uuid, option: Uuid) -> AnswerKind? {
        myVote(on: poll)?.body.vote?.answers.first { $0.optionId == option }?.answer
    }

    /// Whether the poll's closing time has passed.
    public func isClosed(_ poll: ObjectView, now: Date = Date()) -> Bool {
        guard let closesAt = poll.body.poll?.closesAt else { return false }
        return Double(closesAt) / 1000 <= now.timeIntervalSince1970
    }

    private static func newId() -> Uuid {
        UUID().uuidString.lowercased()
    }

    /// A poll that asks for a choice among texts.
    @discardableResult
    public func createChoicePoll(question: String, options: [String], multi: Bool = false, closesAt: Date? = nil) async throws -> Uuid {
        let listed = options.enumerated().map { index, text in PollOption(id: PollsModel.newId(), text: text, slot: nil, pos: Double(index + 1)) }
        return try await create(Poll(question: question, kind: .choice, options: listed, multi: multi, closesAt: closesAt.map { Int64($0.timeIntervalSince1970 * 1000) }))
    }

    /// A poll that asks for dates: every option a slot, any number of them
    /// answered.
    @discardableResult
    public func createDatesPoll(question: String, slots: [Date], closesAt: Date? = nil) async throws -> Uuid {
        let listed = slots.sorted().enumerated().map { index, slot in
            PollOption(id: PollsModel.newId(), text: "", slot: Int64(slot.timeIntervalSince1970 * 1000), pos: Double(index + 1))
        }
        return try await create(Poll(question: question, kind: .dates, options: listed, multi: true, closesAt: closesAt.map { Int64($0.timeIntervalSince1970 * 1000) }))
    }

    private func create(_ poll: Poll) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .poll(poll)) }
    }

    /// One more option at the end of a choice poll.
    public func addOption(to poll: Uuid, text: String) async throws {
        guard var body = snapshot[poll]?.body.poll else { return }
        let last = body.options.map(\.pos).max() ?? 0
        body.options.append(PollOption(id: PollsModel.newId(), text: text, slot: nil, pos: last + 1))
        try await write { try await core.editObject(groupId: groupId, id: poll, body: .poll(body)) }
    }

    /// The signed-in member's whole vote on a poll. The core gives a
    /// member's vote one id per poll, so voting again changes the vote and
    /// adds none.
    @discardableResult
    public func vote(on poll: Uuid, answers: [Answer]) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: poll, body: .vote(Vote(answers: answers))) }
    }

    /// The signed-in member's answer on one option. In a poll that takes
    /// one answer, a yes takes the place of the one before; nil takes the
    /// answer off.
    public func answer(_ poll: Uuid, option: Uuid, _ answer: AnswerKind?) async throws {
        guard let body = snapshot[poll]?.body.poll else { return }
        var answers = myVote(on: poll)?.body.vote?.answers ?? []
        answers.removeAll { $0.optionId == option }
        if let answer {
            if !body.multi, answer == .yes {
                answers.removeAll()
            }
            answers.append(Answer(optionId: option, answer: answer))
        }
        try await vote(on: poll, answers: answers)
    }
}
