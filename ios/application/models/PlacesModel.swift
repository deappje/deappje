import DeappjeCore
import Foundation
import Observation

/// The Map section's list: the group's recommendations, its venues by
/// category. No map yet: every embedded map fetches tiles from a third
/// party, which then sees the area a device looks at; the map comes with
/// tiles the project serves itself (docs/01-deappje/08-map.md). Until
/// then a venue's position is typed as coordinates.
@MainActor
@Observable
public final class PlacesModel: SectionModel {
    /// Venues, and what is said under them.
    public override var kinds: [ObjectKind] {
        [.venue, .comment, .reaction]
    }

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

    /// A position as a person types it: both empty is no position, both
    /// numbers is one; whether it is on the map at all is the core's to say.
    public static func position(latitude: String, longitude: String) -> Result<Geo?, FormProblem> {
        let (lat, lng) = (latitude.trimmingCharacters(in: .whitespacesAndNewlines), longitude.trimmingCharacters(in: .whitespacesAndNewlines))
        if lat.isEmpty, lng.isEmpty { return .success(nil) }
        func number(_ text: String) -> Double? {
            // A coordinate has one separator and no grouping: a point as a
            // map writes it, or a comma as the person's keyboard may. Read
            // by the phone's own number rules, "4.9" would be forty-nine
            // where a point groups thousands.
            Double(text.replacingOccurrences(of: ",", with: "."))
        }
        guard let latitude = number(lat), let longitude = number(lng) else {
            return .failure(FormProblem("Give both a latitude and a longitude, as numbers, or neither."))
        }
        return .success(Geo(lat: latitude, lng: longitude))
    }

    /// A position as text, to read and to type again.
    public static func text(of geo: Geo) -> (latitude: String, longitude: String) {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...6)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))
        return (geo.lat.formatted(style), geo.lng.formatted(style))
    }

    /// A new venue; its position as coordinates, where the person typed
    /// them. There is no map to pick it on yet.
    @discardableResult
    public func addVenue(name: String, category: VenueCategory, address: String = "", url: String = "", notes: String = "", geo: Geo? = nil) async throws -> Uuid {
        let venue = Venue(name: name, category: category, address: address, geo: geo, url: url, notes: notes)
        return try await write { try await core.createObject(groupId: groupId, parentId: nil, body: .venue(venue)) }
    }

    /// A venue changed through its form.
    public func update(_ id: Uuid, name: String, category: VenueCategory, address: String, url: String, notes: String, geo: Geo?) async throws {
        let venue = Venue(name: name, category: category, address: address, geo: geo, url: url, notes: notes)
        try await write { try await core.editObject(groupId: groupId, id: id, body: .venue(venue)) }
    }
}
