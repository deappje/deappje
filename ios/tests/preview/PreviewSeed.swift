import CoreGraphics
import DeappjeApp
import DeappjeCore
import Foundation
import ImageIO
import TestSupport
import UniformTypeIdentifiers

/// The preview's group: two members, something in every section, written
/// through the same core calls the screens make.
enum PreviewSeed {
    struct Seeded {
        let me: Phone
        let other: Phone
        /// A member who reads only.
        let viewer: Phone
        let group: Uuid
    }

    /// A picture to look at: a diagonal gradient between two colours.
    static func picture(_ width: Int, _ height: Int, from: (CGFloat, CGFloat, CGFloat), to: (CGFloat, CGFloat, CGFloat)) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let colors = [CGColor(red: from.0, green: from.1, blue: from.2, alpha: 1), CGColor(red: to.0, green: to.1, blue: to.2, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    /// What `-state refused` shows: the signed-in member wrote a post and
    /// renamed a list without a network, was made a viewer meanwhile, and
    /// the sync that follows is refused both.
    @MainActor
    static func refuse(_ world: World, _ seeded: Seeded, _ model: AppModel) async throws {
        let g = seeded.group
        try await seeded.me.core.setMemberRole(groupId: g, userId: seeded.other.userId, role: "admin")
        world.server.setOffline(offline: true)
        let timeline = TimelineModel(context: model.context(for: g))
        _ = try await timeline.post("We leave at nine, bring the big tent")
        let lists = ListsModel(context: model.context(for: g))
        await lists.load()
        if let list = lists.lists.first {
            try await lists.rename(list.id, title: "Shopping for Saturday")
        }
        world.server.setOffline(offline: false)
        try await seeded.other.core.setMemberRole(groupId: g, userId: seeded.me.userId, role: "viewer")
        await model.sync()
    }

    /// From the seed on, the world's clock is the simulator's: the seed
    /// is written hours in the past, and a share, its end and a position's
    /// age (CoreLocation stamps its positions with the real time) need the
    /// time it is.
    static func followRealTime(_ world: World) {
        func behind() -> Int64 {
            Int64(Date().timeIntervalSince1970 * 1000) - world.clock.nowMs()
        }
        world.clock.advance(ms: max(0, behind()))
        Task.detached {
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                let late = behind()
                if late > 0 {
                    world.clock.advance(ms: late)
                }
            }
        }
    }

    /// What `-state sharing` shows: Bob shares his position for an hour,
    /// taken four minutes ago, and the signed-in member's phone has it.
    @MainActor
    static func share(_ world: World, _ seeded: Seeded, _ model: AppModel) async throws {
        let g = seeded.group
        try await seeded.other.core.shareLocation(groupId: g, untilMs: world.clock.nowMs() + hourMs)
        _ = try await seeded.other.core.locationFix(lat: 52.3731, lng: 4.8922, accuracyM: 12, atMs: world.clock.nowMs() - 4 * 60 * 1000)
        _ = try await seeded.other.core.sync()
        await model.sync()
    }

    @MainActor
    static func make(_ world: World) async throws -> Seeded {
        let (userA, userB, userC) = world.users()
        let me = try await world.phone(userA)
        let other = try await world.phone(userB)
        let viewer = try await world.phone(userC)
        let g = try await newGroup(me, "Weekend crew")
        try await addMember(me, other, g)
        try await addMember(me, viewer, g, role: "viewer")
        _ = try await me.core.createObject(groupId: g, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Anna", avatar: Data(), birthday: Birthday(month: 5, day: 17, year: nil))))
        _ = try await other.core.createObject(groupId: g, parentId: nil, body: .memberProfile(MemberProfile(displayName: "Bob", avatar: Data(), birthday: nil)))
        try await syncAll(me, other, me)

        let mine = GroupContext(core: me.core, groupId: g, userId: userA, role: "admin")
        let theirs = GroupContext(core: other.core, groupId: g, userId: userB, role: "member")
        let sunset = try Media.prepare(picture(1600, 1200, from: (0.98, 0.55, 0.2), to: (0.35, 0.15, 0.5)), quality: .standard)
        let sea = try Media.prepare(picture(1200, 1600, from: (0.1, 0.5, 0.8), to: (0.8, 0.95, 1)), quality: .standard)

        // Timeline.
        let timelineB = TimelineModel(context: theirs)
        let timelineA = TimelineModel(context: mine)
        _ = try await timelineA.post("Who is in for the lake on Saturday?")
        world.clock.advance(ms: 20 * 60 * 1000)
        let photoPost = try await timelineB.post("Last time looked like this", photos: [sunset, sea])
        await timelineA.settle()
        _ = try await timelineA.comment(on: photoPost, text: "That light!")
        _ = try await timelineA.react(to: photoPost, emoji: "❤️")
        _ = try await timelineB.react(to: photoPost, emoji: "🎉")
        world.clock.advance(ms: 20 * 60 * 1000)

        try await seedSections(world, me: me, other: other, g: g, mine: mine, theirs: theirs, pictures: [sunset, sea])
        try await syncAll(me, other, me, viewer)
        // A second device of mine that asked for the keys and waits: what
        // the approvals screen is for.
        let second = try await world.phone(userA)
        _ = try await second.core.sync()
        return Seeded(me: me, other: other, viewer: viewer, group: g)
    }
}
