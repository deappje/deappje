import DeappjeCore
import Foundation
import Observation

/// One group's venues, as a list by category. No map: every embedded map
/// fetches tiles from a third party, which then sees the area a device
/// looks at; the map comes with tiles the project serves itself
/// (docs/01-deappje/07-shells.md).
@MainActor
@Observable
public final class PlacesModel: SectionModel {
    /// The categories in the order the list shows them.
    public static let categories: [VenueCategory] = [.bar, .pub, .club, .restaurant, .other]

    /// A category's name on the list.
    public static func title(of category: VenueCategory) -> String {
        switch category {
        case .bar: "Bars"
        case .pub: "Pubs"
        case .club: "Clubs"
        case .restaurant: "Restaurants"
        case .other: "Other places"
        }
    }

    /// The venues, by name.
    public var venues: [ObjectView] {
        snapshot.all(.venue).sorted { a, b in
            let order = (a.body.venue?.name ?? "").localizedCaseInsensitiveCompare(b.body.venue?.name ?? "")
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    /// One category and the venues in it.
    public struct Category: Identifiable, Equatable, Sendable {
        public let category: VenueCategory
        public let venues: [ObjectView]

        public var id: UInt32 { category.rawValue }
    }

    /// The venues by category: the categories that have one, in their
    /// fixed order, each category's venues by name.
    public var byCategory: [Category] {
        let all = venues
        return PlacesModel.categories.compactMap { category in
            let inIt = all.filter { $0.body.venue?.category == category }
            return inIt.isEmpty ? nil : Category(category: category, venues: inIt)
        }
    }

    /// A new venue. Where it is on the map is not asked: there is no map
    /// to put it on yet.
    @discardableResult
    public func addVenue(name: String, category: VenueCategory, address: String = "", url: String = "", notes: String = "") async throws -> Uuid {
        let venue = Venue(name: name, category: category, address: address, geo: nil, url: url, notes: notes)
        return try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .venue(venue)) }
    }

    /// A venue changed through its form; a position another shell gave it stays.
    public func update(_ id: Uuid, name: String, category: VenueCategory, address: String, url: String, notes: String) async throws {
        let geo = snapshot[id]?.body.venue?.geo
        let venue = Venue(name: name, category: category, address: address, geo: geo, url: url, notes: notes)
        try await write { try await core.editObject(groupId: groupId, id: id, body: .venue(venue)) }
    }
}
