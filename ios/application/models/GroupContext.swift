import DeappjeCore
import Foundation
import Observation

/// The objects of one group as the core listed them, indexed for a screen:
/// by id, by parent and by type. Nothing is computed from their fields.
public struct GroupSnapshot: Sendable {
    public static let empty = GroupSnapshot(objects: [])

    /// Every live object this device can read.
    public let objects: [ObjectView]
    private let byId: [Uuid: ObjectView]
    private let byParent: [Uuid: [ObjectView]]
    private let byKind: [ObjectKind: [ObjectView]]

    public init(objects: [ObjectView]) {
        self.objects = objects
        byId = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        byParent = Dictionary(grouping: objects.filter { $0.parentId != nil }, by: { $0.parentId ?? "" })
        byKind = Dictionary(grouping: objects, by: \.kind)
    }

    public subscript(id: Uuid) -> ObjectView? {
        byId[id]
    }

    /// The objects of a type.
    public func all(_ kind: ObjectKind) -> [ObjectView] {
        byKind[kind] ?? []
    }

    /// The children of a type under a parent, oldest first.
    public func children(of parent: Uuid, _ kind: ObjectKind) -> [ObjectView] {
        (byParent[parent] ?? []).filter { $0.kind == kind }.sorted(by: GroupSnapshot.oldestFirst)
    }

    /// The comments under an object, oldest first.
    public func comments(of parent: Uuid) -> [ObjectView] {
        children(of: parent, .comment)
    }

    /// The reactions on an object, one per member who reacted.
    public func reactions(of parent: Uuid) -> [ObjectView] {
        children(of: parent, .reaction)
    }

    /// The photos under a post, an album or a message, oldest first.
    public func photos(of parent: Uuid) -> [ObjectView] {
        children(of: parent, .photo)
    }

    /// The name a member gave themselves in this group, if they did.
    public func displayName(of userId: Uuid) -> String? {
        all(.memberProfile).first { $0.author == userId }?.body.memberProfile?.displayName
    }

    /// The order of a list read top to bottom in time.
    public static func oldestFirst(_ a: ObjectView, _ b: ObjectView) -> Bool {
        (a.authoredAtMs, a.id) < (b.authoredAtMs, b.id)
    }

    /// The order of a feed.
    public static func newestFirst(_ a: ObjectView, _ b: ObjectView) -> Bool {
        (a.authoredAtMs, a.id) > (b.authoredAtMs, b.id)
    }
}

/// What every screen of one group shares: the core, the group, who is
/// signed in and with which role, and the sync that follows a write.
@MainActor
public final class GroupContext {
    public let core: Core
    public let groupId: Uuid
    public let userId: Uuid
    /// The signed-in member's role, as the last `knownGroups` had it; empty
    /// when the server did not say. The group's screen keeps it current.
    public var role: String
    /// What the person set on this device.
    public let preferences: Preferences
    /// The files this device keeps a copy of whatever the bucket does:
    /// the tickets its person holds.
    public let pinned: Storage
    /// The group this one is a subgroup of, as the last `knownGroups` had
    /// it; nil for a group of its own.
    public var parentGroupId: Uuid?
    private let syncNow: @MainActor () async -> Void

    /// `sync` is the app's own (it keeps the offline indicator); without
    /// one the context syncs the core itself.
    public init(core: Core, groupId: Uuid, userId: Uuid, role: String = "", preferences: Preferences? = nil, pinned: Storage? = nil, sync: (@MainActor () async -> Void)? = nil) {
        self.core = core
        self.groupId = groupId
        self.userId = userId
        self.role = role
        self.preferences = preferences ?? Preferences()
        self.pinned = pinned ?? MemoryFiles()
        syncNow = sync ?? { _ = try? await core.sync() }
    }

    /// What a photo picked for this group is resized to before the core
    /// gets it.
    public var uploadQuality: UploadQuality {
        preferences.uploadQuality(for: groupId)
    }

    /// A viewer reads only; the core refuses its writes, so the screens do
    /// not offer them.
    public var canWrite: Bool {
        role != "viewer"
    }

    /// Whether the signed-in member is an admin of the group.
    public var isAdmin: Bool {
        role == "admin"
    }

    /// The group's objects of the kinds a screen shows, as the core has
    /// them now (`listObjectsOf`): only those rows are opened, not the
    /// whole group. No kind named is every kind.
    public func snapshot(of kinds: [ObjectKind] = []) async -> GroupSnapshot {
        let objects = (try? await core.listObjectsOf(groupId: groupId, objectTypes: kinds.map(\.typeName), parentId: nil)) ?? []
        return GroupSnapshot(objects: objects)
    }

    /// Pulls and pushes. A write is in the core's outbox until then, and a
    /// sync that fails leaves it there for the next one.
    public func sync() async {
        await syncNow()
    }
}

/// The model of one section of a group: the snapshot its screen draws
/// from, and the writes every section shares (comments, reactions,
/// deletes). Every write is followed by a sync and a fresh read.
@MainActor
@Observable
public class SectionModel {
    public let context: GroupContext
    /// The group's objects as last read.
    public private(set) var snapshot = GroupSnapshot.empty
    /// What the last write was refused with, for the screen; nil once a
    /// write went through.
    public var lastError: String?
    /// The group's members as the server last listed them: who a todo is
    /// for, who shares an expense. Read by `loadMembers`.
    public private(set) var members: [Membership] = []

    public init(context: GroupContext) {
        self.context = context
    }

    public var groupId: Uuid { context.groupId }
    public var userId: Uuid { context.userId }
    public var core: Core { context.core }

    /// The kinds of object this section's screen shows: what `load` reads
    /// out of the core, beside the members' profiles for their names. A
    /// section names its own; none named is the whole group.
    public var kinds: [ObjectKind] { [] }

    /// Reads the section's objects out of the core's store.
    public func load() async {
        let kinds = self.kinds
        snapshot = await context.snapshot(of: kinds.isEmpty ? [] : kinds + [.memberProfile])
    }

    /// Whether the members listed are what the server just said; false
    /// when it could not be reached and they are as this device last
    /// heard them.
    public private(set) var membersFresh = true

    /// Who is in the group: from the server, or as it last listed them
    /// when it cannot be reached (`knownMembers`). What was listed before
    /// stays when the device never heard and cannot ask.
    public func loadMembers() async {
        if let known = try? await core.knownMembers(groupId: groupId) {
            members = known.members
            membersFresh = known.fresh
        }
    }

    /// Pulls and pushes, then reads again.
    public func settle() async {
        await context.sync()
        await load()
    }

    /// Runs a write, then syncs and reads again; a refusal is kept for the
    /// screen and thrown on.
    @discardableResult
    public func write<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            let result = try await operation()
            lastError = nil
            await settle()
            return result
        } catch {
            lastError = ErrorText.describe(error)
            await load()
            throw error
        }
    }

    /// Whether the signed-in member wrote the object: what decides the edit
    /// of a post, a comment or a message.
    public func isMine(_ object: ObjectView) -> Bool {
        object.author == userId
    }

    /// Whether the screen offers edit and delete on a post, a comment or a
    /// message: on one's own only. The core refuses another member's edit;
    /// the screen keeps the delete to the author as well.
    public func canChange(_ object: ObjectView) -> Bool {
        context.canWrite && isMine(object)
    }

    /// The author's name in this group, or a short form of their id.
    public func authorName(_ object: ObjectView) -> String {
        name(of: object.author)
    }

    /// A member's name in this group, or a short form of their id; the
    /// signed-in member is "You" ("you" inside a sentence).
    public func name(of userId: Uuid, inSentence: Bool = false) -> String {
        if userId == self.userId { return inSentence ? "you" : "You" }
        return snapshot.displayName(of: userId) ?? String(userId.prefix(8))
    }

    // MARK: What hangs under anything

    public func comments(of parent: Uuid) -> [ObjectView] {
        snapshot.comments(of: parent)
    }

    public func reactions(of parent: Uuid) -> [ObjectView] {
        snapshot.reactions(of: parent)
    }

    /// The signed-in member's reaction on an object, if they left one.
    public func myReaction(on parent: Uuid) -> ObjectView? {
        snapshot.reactions(of: parent).first { $0.author == userId }
    }

    /// A comment under an object.
    @discardableResult
    public func comment(on parent: Uuid, text: String) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: parent, body: .comment(Comment(text: text))) }
    }

    /// New text for an own comment.
    public func editComment(_ id: Uuid, text: String) async throws {
        try await write { try await core.editObject(groupId: groupId, id: id, body: .comment(Comment(text: text))) }
    }

    /// The member's one reaction on an object: a second one replaces the
    /// first (the core gives both the same id).
    @discardableResult
    public func react(to parent: Uuid, emoji: String) async throws -> Uuid {
        try await write { try await core.createObject(groupId: groupId, parentId: parent, body: .reaction(Reaction(emoji: emoji))) }
    }

    /// Takes the member's reaction off an object.
    public func removeReaction(from parent: Uuid) async throws {
        guard let mine = myReaction(on: parent) else { return }
        try await delete(mine.id)
    }

    /// Deletes an object and what hangs under it.
    public func delete(_ id: Uuid) async throws {
        try await write { try await core.deleteObject(groupId: groupId, id: id) }
    }

    // MARK: Photos

    public func photos(of parent: Uuid) -> [ObjectView] {
        snapshot.photos(of: parent)
    }

    /// A picked image, resized to this group's upload quality, with its
    /// thumbnail: what `addPhoto` and a post's photos take. The work is
    /// done off the main actor.
    public func prepare(_ picked: Data) async throws -> PreparedImage {
        let quality = context.uploadQuality
        do {
            return try await Task.detached(priority: .userInitiated) { try Media.prepare(picked, quality: quality) }.value
        } catch {
            lastError = "That file is not a picture this phone can read."
            throw error
        }
    }

    /// A photo under a post, an album or a message: the object with its
    /// thumbnail, the file handed to the core for the `full` slot
    /// (`attachFile`, with or without a network: the next sync uploads it
    /// before the photo that names it), then the reference, with the
    /// file's name and kind, into the object. Part of a larger write; no
    /// sync here.
    func attach(_ image: PreparedImage, to parent: Uuid, caption: String = "") async throws -> Uuid {
        var photo = Photo(width: image.width, height: image.height, takenAt: image.takenAtMs, caption: caption, thumbnail: image.thumbnail, full: nil)
        let id = try await core.createObject(groupId: groupId, parentId: parent, body: .photo(photo))
        do {
            var file = try await core.attachFile(groupId: groupId, objectId: id, slot: "full", bytes: image.full)
            file.name = image.name
            file.mediaType = image.mediaType
            photo.full = file
            try await core.editObject(groupId: groupId, id: id, body: .photo(photo))
        } catch {
            // No file, no photo: a photo whose file the core would not
            // take is taken back out of the outbox.
            try? await core.deleteObject(groupId: groupId, id: id)
            throw error
        }
        return id
    }

    /// A photo under a post, an album or a message, then a sync.
    @discardableResult
    public func addPhoto(_ image: PreparedImage, to parent: Uuid, caption: String = "") async throws -> Uuid {
        try await write { try await attach(image, to: parent, caption: caption) }
    }

    /// A photo's caption, its one editable part.
    public func setCaption(_ id: Uuid, caption: String) async throws {
        guard var photo = snapshot[id]?.body.photo else { return }
        photo.caption = caption
        try await write { try await core.editObject(groupId: groupId, id: id, body: .photo(photo)) }
    }

    /// The full-size image of a photo, fetched and decrypted by the core.
    /// `FileGone` when the server no longer keeps it.
    public func fullImage(of id: Uuid) async throws -> Data? {
        guard let file = snapshot[id]?.body.photo?.full else { return nil }
        return try await download(file, of: id)
    }

    /// An object's file, fetched and decrypted by the core. The server
    /// keeps a file for 28 days: when the download says it is not there,
    /// the group's other devices are asked for it (`requestFile`), and
    /// `FileGone` says whether there was anybody to ask. One that still
    /// has the file puts it back, and a later sync says so
    /// (`SyncReport.filesAnswered`).
    public func download(_ file: FileRef, of object: Uuid) async throws -> Data {
        do {
            return try await core.downloadFile(groupId: groupId, objectId: object, file: file)
        } catch where ErrorText.isGone(error) {
            let asked = (try? await core.requestFile(groupId: groupId, objectId: object)) ?? false
            throw FileGone(asked: asked)
        }
    }
}

/// A file the server no longer keeps, and whether the group's other
/// devices were asked to put it back.
public struct FileGone: Error, Equatable, Sendable {
    /// Whether another device holds the group and was asked. False when
    /// this is the only one: nobody can put the file back.
    public let asked: Bool

    public init(asked: Bool) {
        self.asked = asked
    }

    /// What the screen says in place of the file.
    public var text: String {
        asked
            ? "The server no longer keeps this file. The group's other phones were asked for it: it opens here once one that still has it has synced."
            : "The server no longer keeps this file, and no other device in the group has it."
    }
}
