import DeappjeApp
import DeappjeCore
import Foundation
import TestSupport
import XCTest

/// Feature suite, "Derivations" as a screen shows them
/// (docs/01-deappje/03-testing.md, F70 to F79): what no object holds
/// comes from one call of the core, and a scenario asserts that the model
/// shows what that call answers, never a number of the shell's own.
@MainActor
final class DerivedFeatureTests: XCTestCase {
    private let world = World(seed: 21)

    /// A (the admin) and B in a group B joined, each with a name in it.
    private func pair(_ name: String) async throws -> (a: Phone, b: Phone, g: Uuid) {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, name)
        try await addMember(a, b, g)
        _ = try await a.core.createObject(groupId: g, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Anna", avatar: Data(), birthday: nil)))
        _ = try await b.core.createObject(groupId: g, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Bob", avatar: Data(), birthday: nil)))
        try await syncAll(a, b, a)
        return (a, b, g)
    }

    private func image(_ seed: UInt8) -> PreparedImage {
        PreparedImage(full: Data((0..<500).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }), width: 640, height: 480, thumbnail: Data([seed, 2, 3, 4]), takenAtMs: nil)
    }

    func testF70Timeline() async throws {
        let (a, b, g) = try await pair("Timeline")
        let timelineA = TimelineModel(context: context(a, g, role: "admin"))
        let timelineB = TimelineModel(context: context(b, g))
        let photosB = PhotosModel(context: context(b, g))

        // A posts; B puts a photo, a comment and a reaction under it, and
        // thirteen photos into an album: twelve within the hour, and one
        // more than an hour after the first.
        let p = try await timelineA.post("The lake, last summer")
        await timelineB.settle()
        let underPost = try await timelineB.addPhoto(image(1), to: p)
        let comment = try await timelineB.comment(on: p, text: "That light!")
        _ = try await timelineB.react(to: p, emoji: "❤️")
        let album = try await photosB.createAlbum(title: "Summer")
        var inAlbum: [Uuid] = []
        for i in 0..<12 {
            inAlbum.append(try await photosB.addPhoto(image(UInt8(10 + i)), to: album))
        }
        world.clock.advance(ms: hourMs + 60_000)
        let late = try await photosB.addPhoto(image(99), to: album)
        await timelineA.settle()
        await timelineB.settle()

        // The timeline is what the core answers, the same on both phones.
        let fromCoreA = await a.core.timeline(groupId: g, kinds: [], offset: 0, limit: 0)
        let fromCoreB = await b.core.timeline(groupId: g, kinds: [], offset: 0, limit: 0)
        XCTAssertEqual(timelineA.entries, fromCoreA)
        XCTAssertEqual(timelineB.entries, fromCoreB)
        XCTAssertFalse(timelineA.hasMore)
        XCTAssertEqual(timelineA.entries.map(\.kind), [.photoAdded, .photoAdded, .albumCreated, .post])
        XCTAssertEqual(timelineA.entries.map(\.kind), timelineB.entries.map(\.kind))

        // Activity is folded by the core and said in one line; the count
        // in the line is the entry's.
        let (one, twelve, made, post) = (timelineA.entries[0], timelineA.entries[1], timelineA.entries[2], timelineA.entries[3])
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one.objectIds, [late])
        XCTAssertEqual(timelineA.line(for: one), "Bob added a photo to Summer")
        XCTAssertEqual(twelve.count, 12)
        XCTAssertEqual(twelve.objectIds, inAlbum.reversed(), "newest first")
        XCTAssertEqual(twelve.actor, b.userId)
        XCTAssertEqual(twelve.subjectId, album)
        XCTAssertEqual(twelve.subjectTitle, "Summer")
        XCTAssertEqual(timelineA.line(for: twelve), "Bob added \(twelve.count) photos to Summer")
        XCTAssertEqual(timelineB.line(for: timelineB.entries[1]), "You added 12 photos to Summer")
        XCTAssertEqual(timelineA.line(for: made), "Bob made the album Summer")
        // Each leads to what it is about.
        XCTAssertEqual(timelineA.target(of: one), .album(album))
        XCTAssertEqual(timelineA.target(of: twelve), .album(album))
        XCTAssertEqual(timelineA.target(of: made), .album(album))
        XCTAssertEqual(timelineA.target(of: post), TimelineTarget.none)

        // A post carries its photos, its comments and its reactions as the
        // core counted them; `mine` only for who reacted.
        XCTAssertEqual(timelineA.object(of: post)?.id, p)
        XCTAssertEqual(timelineA.line(for: post), "The lake, last summer")
        XCTAssertEqual(timelineA.photos(of: post).map(\.id), [underPost])
        XCTAssertEqual(timelineA.comments(of: post).map(\.id), [comment])
        XCTAssertEqual(post.reactions, [ReactionCount(emoji: "❤️", count: 1, mine: false)])
        XCTAssertEqual(timelineB.entries[3].reactions, [ReactionCount(emoji: "❤️", count: 1, mine: true)])
        _ = try await timelineA.react(to: p, emoji: "❤️")
        XCTAssertEqual(timelineA.entries[3].reactions, [ReactionCount(emoji: "❤️", count: 2, mine: true)])
        XCTAssertEqual(timelineA.posts.map(\.id), [p])

        // The filter keeps the kinds named; the pages are the core's.
        await timelineA.show([.post])
        XCTAssertEqual(timelineA.entries.map(\.kind), [.post])
        await timelineA.show([.photoAdded])
        XCTAssertEqual(timelineA.entries.map(\.count), [1, 12])
        await timelineA.show([])
        timelineA.pageSize = 2
        await timelineA.load()
        let firstPage = await a.core.timeline(groupId: g, kinds: [], offset: 0, limit: 2)
        XCTAssertEqual(timelineA.entries, firstPage)
        XCTAssertEqual(timelineA.entries.count, 2)
        XCTAssertTrue(timelineA.hasMore)
        await timelineA.loadMore()
        XCTAssertEqual(timelineA.entries.count, 4)
        XCTAssertFalse(timelineA.hasMore)
        timelineA.pageSize = 50

        // A post in a subgroup shows in the parent's timeline, under the
        // subgroup's name and leading to it, on a phone that holds both;
        // not on one that does not.
        let sub = try await a.core.createGroup(parentGroupId: g)
        _ = try await a.core.createObject(groupId: sub, parentId: nil, body: profile("The surprise"))
        _ = try await a.core.createObject(groupId: sub, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Anna", avatar: Data(), birthday: nil)))
        let secret = try await a.core.createObject(groupId: sub, parentId: nil, body: .post(Post(text: "Cake at eight")))
        await timelineA.settle()
        let elsewhere = try XCTUnwrap(timelineA.entries.first)
        XCTAssertEqual(elsewhere.kind, .post)
        XCTAssertEqual(elsewhere.groupId, sub)
        XCTAssertEqual(elsewhere.objectIds, [secret])
        XCTAssertTrue(timelineA.isElsewhere(elsewhere))
        XCTAssertEqual(timelineA.subgroupName(of: elsewhere), "The surprise")
        XCTAssertEqual(timelineA.line(for: elsewhere), "Cake at eight")
        XCTAssertEqual(timelineA.target(of: elsewhere), .group(sub))
        XCTAssertEqual(timelineA.posts.map(\.id), [p], "the group's own posts")
        await timelineB.settle()
        XCTAssertFalse(timelineB.entries.contains { $0.groupId == sub })
        // And still does after a restart without the server.
        let network = PhoneNetwork(to: world.server)
        network.down = true
        let restarted = world.restarted(a, via: network)
        let offline = TimelineModel(context: GroupContext(core: restarted.core, groupId: g, userId: a.userId))
        await offline.load()
        XCTAssertEqual(offline.entries.first?.groupId, sub)
        XCTAssertEqual(offline.subgroupName(of: try XCTUnwrap(offline.entries.first)), "The surprise")
        XCTAssertEqual(offline.entries.map(\.kind), timelineA.entries.map(\.kind))

        // A deleted album leaves no entry.
        try await photosB.delete(album)
        await timelineA.settle()
        XCTAssertEqual(timelineA.entries.map(\.kind), [.post, .post])
    }
}
