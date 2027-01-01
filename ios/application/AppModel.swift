import DeappjeCore
import Foundation
import Observation
import os

/// The app's state over the one `Core`: who is signed in, the groups, the
/// approver's list, the sync schedule and the wake-ups. Every screen reads
/// it; nothing here parses an object value or touches a key, the core does
/// (docs/01-deappje/01-architecture.md, "The shells").
@MainActor
@Observable
public final class AppModel: WakeUpTarget {
    /// Where the session stands.
    public enum State: Equatable, Sendable {
        /// Asking the kept session.
        case starting
        /// No session: the sign-in screen.
        case signedOut
        /// Signed in as the user.
        case signedIn(userId: Uuid)
    }

    /// The screen the session's state puts up.
    public enum Screen: Equatable, Sendable {
        /// The kept session is being asked.
        case starting
        /// The one button: Sign in with Basable.
        case signIn
        /// The groups, and everything under them.
        case groups
    }

    /// The screen for the session's state.
    public var screen: Screen {
        switch state {
        case .starting: .starting
        case .signedOut: .signIn
        case .signedIn: .groups
        }
    }

    /// How often a sync runs while the app is active.
    public static let syncInterval: Duration = .seconds(30)

    public let core: Core
    /// What the person set on this device (the upload quality).
    public let preferences: Preferences
    /// Where this device keeps the tickets its person holds.
    public let pinned: Storage
    /// The groups' calendars copied into the phone's own, where its
    /// person turned that on.
    public let calendarMirror: CalendarMirror
    /// This phone's live location: the shares that run and the
    /// positioning that follows them.
    public let positions: PositionSharing
    public private(set) var state: State = .starting
    /// The groups, as the last `knownGroups` had them: from the server, or as this phone last heard them.
    public private(set) var groups: [GroupView] = []
    /// Each group's name from its profile, where this device can read it.
    public private(set) var groupNames: [Uuid: String] = [:]
    /// How each group says it is shown, from its profile: a subgroup of
    /// kind `chat` is a side chat in its parent's chat, not a group on
    /// the list.
    public private(set) var groupKinds: [Uuid: GroupKind] = [:]
    /// What is unread in each group, per section, as the core counts it
    /// (`unreadCounts`): the numbers on the groups list.
    public private(set) var unread: [Uuid: GroupUnread] = [:]
    /// A group the server no longer has for this member, which this
    /// device still holds: the person exports it or forgets it.
    public struct GoneGroup: Identifiable, Hashable, Sendable {
        public let id: Uuid
        /// The group's name, from the profile this device still holds.
        public let name: String?
        /// Whether the group was deleted for everyone; otherwise this
        /// member was removed from it.
        public let deleted: Bool

        public init(id: Uuid, name: String?, deleted: Bool) {
            self.id = id
            self.name = name
            self.deleted = deleted
        }
    }

    /// Something a sync did that the person should know of.
    public struct Notice: Identifiable, Equatable, Sendable {
        public let id: Int
        public let text: String
        /// The person's own words that did not go, where the notice is
        /// about a write the server refused: shown under the text, to
        /// copy and write again.
        public let words: String?

        public init(id: Int, text: String, words: String? = nil) {
            self.id = id
            self.text = text
            self.words = words
        }
    }

    /// The groups a sync reported gone and the person has not forgotten yet.
    public private(set) var gone: [GoneGroup] = []
    /// What the last syncs did that the person should know of, newest
    /// last, until dismissed.
    public private(set) var notices: [Notice] = []
    private var noticesMade = 0
    /// The key requests this device may approve.
    public private(set) var pending: [PendingRequestView] = []
    /// This device's fingerprint, what an approver compares.
    public private(set) var fingerprint: String = ""
    /// This device's id.
    public private(set) var deviceId: Uuid = ""
    /// What this device's QR says, as the core makes it: a holder scans it
    /// to approve this device.
    public private(set) var pairingCode: String = ""
    /// The last thing that went wrong, for the screen; nil once something
    /// went right again.
    public var lastError: String?
    /// Whether the last sync found no server: the screens say "Offline"
    /// and keep showing what the phone holds; cleared by the next sync
    /// that gets through.
    public private(set) var offline = false
    /// Whether the groups listed are what the server just said. False
    /// when it could not be reached and they are as this phone last heard
    /// them (`knownGroups`): the screens say so.
    public private(set) var groupsFresh = true
    /// Counts the syncs that got through: a screen reads its group again
    /// when this moves.
    public private(set) var revision = 0
    /// Set by the app: asks the system for a push token (a silent push
    /// needs no permission). Nil in tests.
    public var registerForPush: (@MainActor () -> Void)?

    private let browser: LoginBrowser
    /// An invite link opened while nobody was signed in: joined once
    /// somebody is.
    private var linkToJoin: String?
    /// Whether this launch has gone through every group's tickets once.
    private var ticketsLookedAt = false
    private var syncLoop: Task<Void, Never>?
    /// Whether the server said, since the app started, who the kept
    /// session signs in as. False after a start without it, where the
    /// person is who last signed in (`knownSession`), until it answers.
    private var sessionFresh = false
    /// Whether this device is registered with the server since the app
    /// started: a start without a network leaves it for the first sync
    /// that gets through.
    private var registered = false
    private let log = Logger(subsystem: "nl.deappje.app", category: "model")

    /// `positionSource` is the phone's positioning (memory when none is
    /// given), `clock` the one the core reads (the system's when none is).
    public init(core: Core, browser: LoginBrowser, preferences: Preferences? = nil, pinned: Storage? = nil, deviceCalendar: DeviceCalendar? = nil, positionSource: PositionSource? = nil, clock: Clock? = nil) {
        let preferences = preferences ?? Preferences()
        self.core = core
        self.browser = browser
        self.preferences = preferences
        self.pinned = pinned ?? MemoryFiles()
        calendarMirror = CalendarMirror(core: core, device: deviceCalendar ?? MemoryDeviceCalendar(), preferences: preferences)
        positions = clock.map { PositionSharing(core: core, source: positionSource ?? MemoryPositionSource(), clock: $0) } ?? PositionSharing(core: core, source: positionSource ?? MemoryPositionSource())
        positions.sync = { [weak self] in await self?.sync() }
    }

    // MARK: Session

    /// At launch: who the kept session signs in as (`knownSession`). The
    /// server says when it answers; when it cannot be reached the person
    /// is who last signed in, and the app opens on what the phone holds:
    /// the groups and members as last heard, the objects in its store,
    /// what is written kept for the next sync. Nobody when there is no
    /// session, when the server says it is over, and when the server
    /// cannot be reached and never said whose it is. `activate` is false
    /// when a push launched the app in the background: the session is
    /// restored and the device registered, the foreground's sync and
    /// timer wait for the foreground.
    public func start(activate: Bool = true) async {
        fingerprint = await core.fingerprint()
        deviceId = await core.deviceId()
        pairingCode = await core.pairingCode()
        do {
            if let known = try await core.knownSession() {
                await signedIn(known.identity, fresh: known.fresh, activate: activate)
            } else {
                state = .signedOut
            }
        } catch {
            state = .signedOut
            if ErrorText.isOutage(error) {
                // A session this phone never heard the owner of, and the
                // sign-in service away: asking it again is the retry.
                cannotReachSignIn(retry: .session)
            } else {
                report(error)
            }
        }
    }

    /// What the sign-in screen tries again after the sign-in service could
    /// not be reached: asking about the kept session, or the sign-in.
    public enum SignInRetry: Equatable, Sendable {
        case session
        case login
    }

    /// Set while the sign-in service could not be reached: the screen says
    /// so, never as a failed sign-in, and offers to try again.
    public private(set) var signInRetry: SignInRetry?

    /// Tries again what the sign-in service did not answer.
    public func retrySignIn() async {
        let retry = signInRetry
        signInRetry = nil
        lastError = nil
        switch retry {
        case .session:
            await start()
        case .login, nil:
            await signIn()
        }
    }

    private func cannotReachSignIn(retry: SignInRetry) {
        signInRetry = retry
        lastError = ErrorText.signInUnreachable
    }

    /// Sign in with Basable: the browser, then the code to the core.
    public func signIn() async {
        signInRetry = nil
        do {
            let start = try await core.startLogin(returnTo: AppCore.loginReturnUrl)
            guard let url = URL(string: start.browserUrl) else { throw LoginError.badUrl(start.browserUrl) }
            let callback = try await browser.authenticate(url: url, callbackScheme: AppCore.loginCallbackScheme)
            guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else {
                throw LoginError.noCode(callback)
            }
            let identity = try await core.finishLogin(start: start, code: code)
            await signedIn(identity, fresh: true)
        } catch LoginError.cancelled {
            return
        } catch {
            if ErrorText.isOutage(error) {
                cannotReachSignIn(retry: .login)
            } else {
                report(error)
            }
        }
    }

    private func signedIn(_ identity: Identity, fresh: Bool, activate: Bool = true) async {
        state = .signedIn(userId: identity.id)
        sessionFresh = fresh
        signInRetry = nil
        lastError = nil
        await register()
        registerForPush?()
        await loadGone()
        // A share that ran when the app last stopped runs on, with the
        // positioning, until its end.
        await positions.refresh()
        if activate {
            await activated()
        }
        if let link = linkToJoin {
            linkToJoin = nil
            _ = await join(link: link)
        }
    }

    /// Registers this device with the server, once per launch. Without a
    /// connection that waits for the first sync that gets through.
    private func register() async {
        guard !registered else { return }
        do {
            try await core.registerDevice(platform: "ios")
            registered = true
        } catch {
            if ErrorText.isOutage(error) {
                offline = true
            } else {
                report(error)
            }
        }
    }

    /// After a start without the server: asks it again who the session
    /// signs in as. False when it answers that the session is over, which
    /// signs the phone out; true otherwise, also while it still cannot be
    /// reached.
    private func confirmSession() async -> Bool {
        guard !sessionFresh else { return true }
        do {
            guard let known = try await core.knownSession() else {
                await sessionEnded()
                return false
            }
            sessionFresh = known.fresh
        } catch {
            if !ErrorText.isOutage(error) {
                report(error)
            }
        }
        return true
    }

    /// The server ended the session while the phone could not hear it:
    /// nobody is signed in, and the screens show nobody's groups.
    private func sessionEnded() async {
        deactivated()
        // Nobody's position is sent for a session that is over.
        await positions.stopAll()
        forget()
        lastError = ErrorText.describe(CoreError.NotSignedIn)
    }

    /// What the screens showed of the person who was signed in.
    private func forget() {
        state = .signedOut
        sessionFresh = false
        registered = false
        groups = []
        groupNames = [:]
        groupKinds = [:]
        groupsFresh = true
        unread = [:]
        gone = []
        notices = []
        pending = []
        offline = false
        lastError = nil
        positions.problem = nil
    }

    /// Ends the session and forgets what the screens showed. A share that
    /// runs stops first, and its position is taken down while the session
    /// still can (the core keeps a share across a sign-out).
    public func signOut() async {
        deactivated()
        if !positions.shares.isEmpty {
            await positions.stopAll()
            await sync()
        }
        // A signed-out phone is woken for nobody: the token is cleared
        // while the session still can (an empty token clears).
        try? await core.setPushToken(provider: "apns", token: "")
        var failed: Error?
        do {
            try await core.logout()
        } catch {
            failed = error
        }
        forget()
        if let failed {
            report(failed)
        }
    }

    // MARK: The schedule

    /// On becoming active: a sync and the approver's list at once, then a
    /// sync every `syncInterval` until `deactivated`.
    public func activated() async {
        guard case .signedIn = state else { return }
        syncLoop?.cancel()
        syncLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard (try? await Task.sleep(for: AppModel.syncInterval)) != nil else { return }
                await self?.sync()
            }
        }
        await sync()
        await refreshPending()
    }

    /// On leaving the foreground: the timer stops.
    public func deactivated() {
        syncLoop?.cancel()
        syncLoop = nil
    }

    /// Whether the timer runs.
    public var isSyncing: Bool {
        syncLoop != nil
    }

    // MARK: Sync and wake-ups

    /// One sync of everything, then the groups read again. An outage is the
    /// offline state, not an error: what was written stays in the core's
    /// outbox for the next sync. So is a part of the server that could not
    /// be reached while the rest answered (`SyncFailureKind.unreachable`);
    /// any other failure is said in words, group by group.
    public func sync() async {
        guard case .signedIn = state else { return }
        guard await confirmSession() else { return }
        do {
            let report = try await core.sync()
            offline = report.failures.contains { $0.kind == .unreachable }
            await register()
            lastError = AppModel.failureText(report.failures.map { ($0.groupId, $0.kind) }, names: groupNames)
            for alert in report.pinAlerts {
                log.error("device \(alert.deviceId) offers key \(alert.offered), pinned \(alert.pinned)")
            }
            revision += 1
            await loadGroups()
            await tell(report)
            // The tickets this person holds are fetched at once and kept,
            // so the gate needs no network (06-object-types.md, type 42):
            // every held group at the first sync after a launch, then the
            // groups a sync changed.
            // And a group where a file this phone asked for is back.
            var toLook = ticketsLookedAt ? report.changed : groups.filter(\.holdsKeys).map(\.id)
            for answer in report.filesAnswered where answer.restored && !toLook.contains(answer.groupId) {
                toLook.append(answer.groupId)
            }
            ticketsLookedAt = true
            for groupId in toLook {
                let money = MoneyModel(context: context(for: groupId))
                await money.load()
                await money.pinOwnTickets()
                // And the phone's own calendar follows the group's, where
                // its person turned the mirror on.
                await calendarMirror.refresh(groupId, title: groupNames[groupId] ?? "deappje")
            }
        } catch {
            if ErrorText.isOutage(error) {
                offline = true
                // The groups as this phone last heard them: what a start
                // without the server shows, and said to be not fresh.
                await loadGroups()
            } else {
                report(error)
            }
        }
        // The shares follow whatever the sync did: one it ended at its end
        // (`sharingEnded`), a group that is gone, a writer made a viewer.
        await positions.refresh()
    }

    /// What the banner says when a sync went through for some groups and
    /// not for others: that it is tried again, and under it a line per
    /// kind of failure and group, the group by its name where the phone
    /// knows it. Nil when nothing failed but the network, which the
    /// offline note says.
    public static func failureText(_ failures: [(groupId: Uuid?, kind: SyncFailureKind)], names: [Uuid: String]) -> String? {
        var lines: [String] = []
        for failure in failures {
            let group = failure.groupId.map { names[$0] ?? "a group" }
            guard let line = ErrorText.describe(failure.kind, in: group), !lines.contains(line) else { continue }
            lines.append(line)
        }
        guard !lines.isEmpty else { return nil }
        return (["Part of the last sync did not go through. It is tried again at the next one."] + lines).joined(separator: "\n")
    }

    /// What the footer under the screens says while the server cannot be
    /// reached; nil when the last sync got through.
    public var offlineNote: String? {
        guard offline else { return nil }
        return groupsFresh
            ? "Offline. What you write is kept and sent when the connection is back."
            : "Offline. This is what the phone last heard. What you write is kept and sent when the connection is back."
    }

    /// One line of the notice every screen shows while this phone shares
    /// its position: the group, and when the share ends.
    public struct SharingLine: Identifiable, Equatable, Sendable {
        public let groupId: Uuid
        /// The group's name, where the phone knows it.
        public let groupName: String
        public let text: String

        public var id: Uuid { groupId }
    }

    /// The notice while this phone shares its position, a line per group;
    /// empty when it shares nowhere.
    public var sharingLines: [SharingLine] {
        let now = positions.nowMs
        return positions.shares.map { share in
            let name = groupNames[share.groupId] ?? "a group"
            return SharingLine(groupId: share.groupId, groupName: name, text: "Sharing your location with \(name) until \(PositionSharing.endText(share.untilMs, now: now)).")
        }
    }

    /// What a sync did that is not on any screen by itself: said once, in
    /// words, with the numbers the report carries.
    private func tell(_ report: SyncReport) async {
        for swept in report.retentionSwept {
            let name = await name(of: swept.groupId) ?? "a group"
            notify(swept.messages == 1 ? "1 message in \(name) was older than the group keeps messages, and was deleted." : "\(swept.messages) messages in \(name) were older than the group keeps messages, and were deleted.")
        }
        for dropped in report.editsDropped {
            let name = await name(of: dropped.groupId) ?? "a group"
            notify("A change you made in \(name) was dropped: what you changed was deleted in the meantime.")
        }
        for parked in report.invalid {
            let name = await name(of: parked.groupId) ?? "a group"
            notify("A change you made in \(name) was not sent: \(parked.reason). It waits until you change it again.")
        }
        for alert in report.pinAlerts {
            notify("A device you know offered another key (\(alert.offered) in place of \(alert.pinned)). It was not accepted.")
        }
        for refused in report.writesRefused {
            let name = await name(of: refused.groupId) ?? "a group"
            // A note's writing is bytes only the core reads: the core
            // hands the note's text beside it.
            notify(AppModel.sentence(for: refused, in: name), words: refused.text ?? refused.body?.words)
        }
        // Another device asks for a file the server let go: where this
        // phone kept its own copy (a ticket its person holds), it puts the
        // file back. Bytes that are not that file the core refuses.
        for wanted in report.filesWanted {
            guard let kept = pinned.get(key: MoneyModel.pinName(group: wanted.groupId, share: wanted.objectId, file: wanted.file)) else { continue }
            do {
                _ = try await core.supplyFile(groupId: wanted.groupId, objectId: wanted.objectId, bytes: kept)
            } catch {
                log.error("supplying \(wanted.objectId) failed: \(String(describing: error))")
            }
        }
        // A file this phone asked for: back, or gone for good.
        for answer in report.filesAnswered {
            let name = await name(of: answer.groupId) ?? "a group"
            notify(answer.restored
                ? "A file you asked for in \(name) is back: another phone still had it. Open it again."
                : "A file you asked for in \(name) is gone: no phone in the group had it any more.")
        }
        if !report.groupsGone.isEmpty {
            var kept = preferences.goneGroups.filter { known in !report.groupsGone.contains { $0.groupId == known.groupId } }
            kept.append(contentsOf: report.groupsGone.map { ($0.groupId, $0.deleted) })
            preferences.goneGroups = kept
        }
        await loadGone()
    }

    /// What a write the server refused for good is told as: what it was,
    /// that it did not go and what the group shows instead, and the
    /// server's reason. The words themselves ride beside it.
    static func sentence(for refused: RefusedWrite, in group: String) -> String {
        let what: String
        switch (refused.write, refused.body) {
        case _ where refused.text != nil, (_, .noteUpdate?):
            what = "What you wrote in a note in \(group) was not sent, and is gone from the note on this phone."
        case let ("create", body?):
            what = "Your new \(body.noun) in \(group) was not sent, and is gone from this phone."
        case let ("edit", body?):
            what = "Your change to a \(body.noun) in \(group) was not kept: it is as it was before."
        case ("delete", _):
            what = "Something you deleted in \(group) is back: deleting it was refused."
        default:
            what = "Something you wrote in \(group) was not sent."
        }
        let reason = refused.reason.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return reason.isEmpty ? what : "\(what) The server's reason: \(reason)."
    }

    private func notify(_ text: String, words: String? = nil) {
        noticesMade += 1
        notices.append(Notice(id: noticesMade, text: text, words: words))
    }

    /// Takes a notice off the screen.
    public func dismiss(_ notice: Notice) {
        notices.removeAll { $0.id == notice.id }
    }

    /// A group's name from the profile this device holds, whether or not
    /// the server still lists the group.
    private func name(of groupId: Uuid) async -> String? {
        if let known = groupNames[groupId] { return known }
        return await core.readObject(groupId: groupId, id: core.groupProfileId(groupId: groupId))?.body.groupProfile?.name
    }

    /// The gone groups this device still holds, by name. One the member
    /// is in again is no longer gone.
    private func loadGone() async {
        let current = Set(groups.map(\.id))
        let still = preferences.goneGroups.filter { !current.contains($0.groupId) }
        if still.count != preferences.goneGroups.count {
            preferences.goneGroups = still
        }
        var listed: [GoneGroup] = []
        for entry in still {
            listed.append(GoneGroup(id: entry.groupId, name: await name(of: entry.groupId), deleted: entry.deleted))
        }
        gone = listed
    }

    /// Forgets a group the server no longer has for this member: what this
    /// device still holds of it is removed for good. Refused by the core
    /// for a group that is still the member's.
    public func forget(_ groupId: Uuid) async -> Bool {
        do {
            try await core.forgetGroup(groupId: groupId)
            preferences.goneGroups = preferences.goneGroups.filter { $0.groupId != groupId }
            lastError = nil
            await loadGone()
            await refreshUnread()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// A silent push: the call its reason names (core/AGENTS.md, "Wake-ups").
    public func handle(_ wake: WakeUp) async {
        await WakeUpDispatcher(target: self).dispatch(wake)
    }

    /// The `history_ready` wake-up, handed to the core; the dispatcher
    /// syncs after it.
    public func historyReady(requestId: Uuid, throughSeq: Int64, complete: Bool) async {
        await core.historyReady(requestId: requestId, throughSeq: throughSeq, complete: complete)
    }

    /// The system gave a push token: the server gets it as `apns`.
    public func pushToken(_ deviceToken: Data) async {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        do {
            try await core.setPushToken(provider: "apns", token: hex)
        } catch {
            report(error)
        }
    }

    // MARK: Groups

    /// The groups and their names: from the server, or as this phone last
    /// heard them when it cannot be reached (`knownGroups`), with the
    /// person's role in each either way.
    public func loadGroups() async {
        do {
            let known = try await core.knownGroups()
            let groups = known.groups
            var names: [Uuid: String] = [:]
            var kinds: [Uuid: GroupKind] = [:]
            for group in groups where group.holdsKeys {
                if case let .groupProfile(profile)? = await core.readObject(groupId: group.id, id: core.groupProfileId(groupId: group.id))?.body {
                    names[group.id] = profile.name
                    kinds[group.id] = profile.kind
                }
            }
            self.groups = groups
            groupsFresh = known.fresh
            groupNames = names
            groupKinds = kinds
        } catch {
            if !ErrorText.isOutage(error) {
                report(error)
            }
        }
        await refreshUnread()
    }

    /// Reads the unread counts again: after a sync, and after a section
    /// was shown and so marked seen.
    public func refreshUnread() async {
        let counts = await core.unreadCounts()
        unread = Dictionary(counts.map { ($0.groupId, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// A group as the groups screen lists it.
    public struct GroupRow: Identifiable, Equatable, Sendable {
        public let id: Uuid
        /// The name from the group's profile; nil while this device cannot
        /// read it.
        public let name: String?
        /// Whether the group hangs under the one listed before it.
        public let isSubgroup: Bool
        /// Whether this device still waits for a member to approve it.
        public let waiting: Bool
        /// The signed-in member's role.
        public let role: String
        /// What changed in the group since this device last looked, as the
        /// core counts it.
        public let unread: UInt32

        public init(id: Uuid, name: String?, isSubgroup: Bool, waiting: Bool, role: String, unread: UInt32 = 0) {
            self.id = id
            self.name = name
            self.isSubgroup = isSubgroup
            self.waiting = waiting
            self.role = role
            self.unread = unread
        }
    }

    /// The groups in the order the screen lists them: each group, then the
    /// subgroups under it.
    public var groupRows: [GroupRow] {
        func row(_ group: GroupView, sub: Bool) -> GroupRow {
            GroupRow(id: group.id, name: groupNames[group.id], isSubgroup: sub, waiting: !group.holdsKeys, role: group.role, unread: unread[group.id]?.total ?? 0)
        }
        let ids = Set(groups.map(\.id))
        var rows: [GroupRow] = []
        for group in groups where group.parentGroupId.map({ !ids.contains($0) }) ?? true {
            rows.append(row(group, sub: false))
            for child in groups where child.parentGroupId == group.id && !isSideChat(child) {
                rows.append(row(child, sub: true))
            }
        }
        return rows
    }

    /// Whether a subgroup says of itself that it is a side chat.
    private func isSideChat(_ group: GroupView) -> Bool {
        group.parentGroupId != nil && groupKinds[group.id] == .chat
    }

    /// A side chat as its parent's chat lists it.
    public struct SideChat: Identifiable, Equatable, Sendable {
        public let id: Uuid
        public let name: String
        /// What is unread in it, as the core counts it.
        public let unread: UInt32
    }

    /// The side chats of a group: its subgroups of kind `chat` that this
    /// device can read, by name. A side chat is for those who are in it
    /// (a present for someone who is not).
    public func sideChats(of groupId: Uuid) -> [SideChat] {
        groups.filter { $0.parentGroupId == groupId && isSideChat($0) }
            .map { SideChat(id: $0.id, name: groupNames[$0.id] ?? "Side chat", unread: unread[$0.id]?.total ?? 0) }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    /// A new side chat under a group: a subgroup whose profile says
    /// `chat`, with the members of the parent picked for it. Their devices
    /// ask for its keys at their next sync and a holder approves.
    public func createSideChat(name: String, in parent: Uuid, with members: [Uuid]) async -> Uuid? {
        do {
            let id = try await core.createGroup(parentGroupId: parent)
            let profile = GroupProfile(name: name, description: "", avatar: Data(), messageRetentionMonths: nil, kind: .chat)
            _ = try await core.createObject(groupId: id, parentId: nil, body: .groupProfile(profile))
            for member in members {
                _ = try await core.addMember(groupId: id, userId: member, role: "member")
            }
            await sync()
            return id
        } catch {
            report(error)
            await sync()
            return nil
        }
    }

    /// What the screens of one group share. The sync after a write is this
    /// model's, so the offline indicator follows it.
    public func context(for groupId: Uuid) -> GroupContext {
        var userId = ""
        if case let .signedIn(id) = state { userId = id }
        let group = groups.first { $0.id == groupId }
        let context = GroupContext(core: core, groupId: groupId, userId: userId, role: group?.role ?? "", preferences: preferences, pinned: pinned) { [weak self] in
            await self?.sync()
        }
        context.parentGroupId = group?.parentGroupId
        return context
    }

    /// A new group with its profile, pushed at once.
    public func createGroup(name: String, parentGroupId: Uuid? = nil) async -> Uuid? {
        do {
            let id = try await core.createGroup(parentGroupId: parentGroupId)
            let profile = GroupProfile(name: name, description: "", avatar: Data(), messageRetentionMonths: nil, kind: .group)
            _ = try await core.createObject(groupId: id, parentId: nil, body: .groupProfile(profile))
            await sync()
            return id
        } catch {
            report(error)
            return nil
        }
    }

    /// Joins through a pasted link; the keys come once a holder approves.
    public func join(link: String) async -> JoinResult? {
        do {
            let result = try await core.join(link: link)
            await loadGroups()
            return result
        } catch {
            report(error)
            return nil
        }
    }

    /// An admin deletes a group for everyone: gone from the server with
    /// its subgroups, and from this phone. The other members' phones keep
    /// what they hold until their person forgets it.
    public func deleteGroup(_ groupId: Uuid) async -> Bool {
        do {
            try await core.deleteGroup(groupId: groupId)
            lastError = nil
            await loadGroups()
            await positions.refresh()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// The person deletes their account: out of every group, the groups
    /// they were alone in gone, this phone emptied, signed out.
    public func deleteAccount() async -> Bool {
        deactivated()
        do {
            _ = try await core.deleteAccount()
        } catch {
            report(error)
            return false
        }
        preferences.goneGroups = []
        // Every group went from this phone, and every share with it.
        await positions.refresh()
        state = .signedOut
        groups = []
        groupNames = [:]
        groupKinds = [:]
        unread = [:]
        gone = []
        notices = []
        pending = []
        offline = false
        lastError = nil
        return true
    }

    /// An invite link the system opened the app with (`deappje://join/...`
    /// or the deployment's own `/join/` address): joined at once, or after
    /// the sign-in when nobody is signed in yet. Returns whether the URL
    /// was an invite link.
    @discardableResult
    public func open(_ url: URL) async -> Bool {
        let link = url.absoluteString
        guard link.contains("/join/"), link.contains("#") else { return false }
        if case .signedIn = state {
            _ = await join(link: link)
        } else {
            linkToJoin = link
        }
        return true
    }

    /// Leaves a group: the core forgets it and its keys, and it is gone
    /// from the list. Returns whether the server let the member go.
    public func leaveGroup(_ groupId: Uuid) async -> Bool {
        do {
            try await core.leaveGroup(groupId: groupId)
            lastError = nil
            await loadGroups()
            // A share there ended with the group.
            await positions.refresh()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// An invite link for the group, whole, ready to share.
    public func createInvite(groupId: Uuid) async -> String? {
        do {
            let path = try await core.createInvite(groupId: groupId, role: "member", expiresAtMs: 0, maxUses: 0)
            await sync()
            return Deployment.baseUrl + path
        } catch {
            report(error)
            return nil
        }
    }

    // MARK: Approvals

    /// The approver's list, which no sync lists: asked on every foreground
    /// and on a `key_request` wake-up.
    public func refreshPending() async {
        guard case .signedIn = state else { return }
        do {
            pending = try await core.pendingKeyRequests()
        } catch {
            // Without the server nobody can be approved: the footer says
            // offline, and the list is asked again on the next foreground.
            if ErrorText.isOutage(error) {
                offline = true
            } else {
                report(error)
            }
        }
    }

    /// What the last scan or pasted code led to, in words: how many of
    /// the device's requests were approved, or why none.
    public private(set) var pairingResult: String?

    /// A device's pairing code, scanned off its screen or pasted: the core
    /// checks it against what the server offers and approves every request
    /// of that device. Returns whether anything was approved.
    @discardableResult
    public func pair(scanned text: String) async -> Bool {
        do {
            let approved = try await core.approvePairing(scanned: text.trimmingCharacters(in: .whitespacesAndNewlines))
            pairingResult = approved.count == 1 ? "Approved. That device can now read 1 group." : "Approved. That device can now read \(approved.count) groups."
            await refreshPending()
            return true
        } catch let error as PairingError {
            pairingResult = ErrorText.describe(error)
        } catch {
            pairingResult = ErrorText.describe(error)
        }
        await refreshPending()
        return false
    }

    /// A tap on a request as the screen shows it: the core is handed the
    /// device, its code and the invite's verdict back, and wraps only when
    /// the server still offers the same under the request. What it
    /// refuses is said in words, and the list is read again.
    public func approve(_ request: PendingRequestView) async {
        do {
            try await core.approveKeyRequest(requestId: request.requestId, deviceId: request.deviceId, fingerprint: request.fingerprint, inviteVerified: request.inviteVerified)
            pending.removeAll { $0.requestId == request.requestId }
        } catch let error as ApprovalError {
            lastError = ErrorText.describe(error)
            await refreshPending()
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        log.error("\(String(describing: error))")
        lastError = ErrorText.describe(error)
    }
}

/// What the approvals screen says about a request before the person
/// approves it (docs/01-deappje/02-device.md).
public enum ApprovalAdvice: Equatable, Sendable {
    /// The invite it came through vouches for it.
    case invite
    /// A device in the parent group asking for a subgroup: the person
    /// compares the code with the other screen, and what goes out is
    /// sealed under the parent's key.
    case compare
    /// The invite's tag does not match: not to be approved.
    case mismatch
    /// Nothing vouches for it that a tap could seal its keys under: its
    /// pairing code, scanned or pasted, approves it.
    case pair
}

extension PendingRequestView {
    /// What the core's check of the invite says about the request.
    public var advice: ApprovalAdvice {
        switch inviteVerified {
        case true?: .invite
        case false?: .mismatch
        case nil: needsPairing ? .pair : .compare
        }
    }
}
