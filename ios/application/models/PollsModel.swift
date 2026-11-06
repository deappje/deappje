import DeappjeCore
import Foundation
import Observation

/// One group's polls: a choice among options, or dates (every option a
/// slot). A member has one vote per poll and changes it. How many said
/// what, who they are, what leads, one's own answer and whether the poll
/// has closed are the core's tally (`pollTally`), which the model shows.
@MainActor
@Observable
public final class PollsModel: SectionModel {
    /// Polls and votes.
    public override var kinds: [ObjectKind] {
        [.poll, .vote]
    }

    /// The polls, newest first.
    public var polls: [ObjectView] {
        snapshot.all(.poll).sorted(by: GroupSnapshot.newestFirst)
    }

    /// Each poll's tally, as the core answered it.
    public private(set) var tallies: [Uuid: PollTally] = [:]

    /// Reads the group, then every poll's tally out of the core.
    public override func load() async {
        await super.load()
        var counted: [Uuid: PollTally] = [:]
        for poll in snapshot.all(.poll) {
            counted[poll.id] = await core.pollTally(groupId: groupId, pollId: poll.id)
        }
        tallies = counted
    }

    /// A poll's tally: its options in order with the counts.
    public func tally(of poll: Uuid) -> PollTally? {
        tallies[poll]
    }

    /// Whether an option is among those in the lead, by the core's count.
    public func isLeading(_ option: Uuid, in poll: Uuid) -> Bool {
        tallies[poll]?.leading.contains(option) ?? false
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

    /// The signed-in member's answer on one option, as the tally has it;
    /// nil when they gave none.
    public func myAnswer(on poll: Uuid, option: Uuid) -> AnswerKind? {
        tallies[poll]?.options.first { $0.optionId == option }?.mine
    }

    /// Whether the poll has closed by this device's clock, says the core.
    /// A closed poll takes no more answers in the screen; the core counts
    /// what arrives all the same.
    public func isClosed(_ poll: ObjectView) -> Bool {
        tallies[poll.id]?.closed ?? false
    }

    /// Whether the screen takes an answer on a poll: from one who may
    /// write, while the poll is open.
    public func takesAnswers(_ poll: ObjectView) -> Bool {
        context.canWrite && !isClosed(poll)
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
