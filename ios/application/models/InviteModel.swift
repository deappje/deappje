import CoreGraphics
import DeappjeCore
import Foundation
import Observation

/// An invite being made: the role it gives, how long it holds and how
/// often it can be used, then the link the core made, whole, with its QR.
@MainActor
@Observable
public final class InviteModel {
    /// How long an invite holds.
    public enum Expiry: String, CaseIterable, Identifiable, Sendable {
        case never, day, week, month

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .never: "Never"
            case .day: "After a day"
            case .week: "After a week"
            case .month: "After 30 days"
            }
        }

        /// How long from now, in milliseconds; nil for never.
        var ms: Int64? {
            switch self {
            case .never: nil
            case .day: 24 * 3600 * 1000
            case .week: 7 * 24 * 3600 * 1000
            case .month: 30 * 24 * 3600 * 1000
            }
        }
    }

    /// How often an invite can be used: 0 is as often as anyone likes.
    public static let useChoices: [Int32] = [0, 1, 5, 10, 25]

    public let context: GroupContext
    /// The origin the link's path is put behind: this build's deployment.
    public let origin: String
    /// The role the invite gives: `member`, `viewer` or `admin`.
    public var role = "member"
    public var expiry = Expiry.never
    public var maxUses: Int32 = 0
    /// The link as shared, once made: the origin, `/join/<code>`, and the
    /// secret as its fragment.
    public private(set) var link: String?
    /// What making the invite was refused with.
    public var lastError: String?

    public init(context: GroupContext, origin: String = Deployment.baseUrl) {
        self.context = context
        self.origin = origin
    }

    /// Whether the signed-in member may make an invite: the server lets
    /// an admin.
    public var canInvite: Bool {
        context.isAdmin
    }

    /// The link as a QR code, for another phone's camera.
    public var qr: CGImage? {
        link.flatMap { QRCode.image(for: $0) }
    }

    /// Makes the invite. The sync after it pushes the invite's secret into
    /// the group, so every holder can vouch for whoever comes through it.
    @discardableResult
    public func create(now: Date = Date()) async throws -> String {
        let expires = expiry.ms.map { Int64(now.timeIntervalSince1970 * 1000) + $0 } ?? 0
        do {
            let path = try await context.core.createInvite(groupId: context.groupId, role: role, expiresAtMs: expires, maxUses: maxUses)
            await context.sync()
            let whole = origin + path
            link = whole
            lastError = nil
            return whole
        } catch {
            lastError = ErrorText.describe(error)
            throw error
        }
    }
}
