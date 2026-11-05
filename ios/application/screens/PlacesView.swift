import DeappjeCore
import SwiftUI

/// The Map section, as far as it goes without a map (07-shells.md, "Order",
/// step 4): the group's recommendations, its venues by category.
struct PlacesView: View {
    @Bindable var places: PlacesModel
    @State private var creating = false

    var body: some View {
        List {
            Section {
                if places.byCategory.isEmpty {
                    Text("No recommendations yet")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Recommendations")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
            ForEach(places.byCategory) { category in
                Section(PlacesModel.title(of: category.category)) {
                    ForEach(category.venues, id: \.id) { venue in
                        NavigationLink {
                            VenueView(places: places, venueId: venue.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(venue.body.venue?.name ?? "")
                                if let address = venue.body.venue?.address, !address.isEmpty {
                                    Text(address)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .refreshable { await places.settle() }
        .toolbar {
            if places.context.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New recommendation", systemImage: "plus") { creating = true }
                }
            }
        }
        .sheet(isPresented: $creating) {
            VenueForm(places: places, existing: nil)
        }
    }
}

/// One venue: what was written about it, then the reactions and comments.
public struct VenueView: View {
    @Bindable var places: PlacesModel
    let venueId: Uuid
    @State private var editing = false
    @Environment(\.dismiss) private var dismiss

    public init(places: PlacesModel, venueId: Uuid) {
        self.places = places
        self.venueId = venueId
    }

    private var venue: ObjectView? {
        places.snapshot[venueId]
    }

    public var body: some View {
        List {
            if let venue, let body = venue.body.venue {
                Section {
                    LabeledContent("Kind", value: PlacesModel.title(of: body.category))
                    if !body.address.isEmpty {
                        LabeledContent("Address", value: body.address)
                    }
                    if !body.url.isEmpty {
                        if let link = URL(string: body.url), link.scheme == "https" || link.scheme == "http" {
                            Link(destination: link) {
                                LabeledContent("Website", value: body.url)
                            }
                        } else {
                            LabeledContent("Website", value: body.url)
                        }
                    }
                    if let geo = body.geo {
                        LabeledContent("Position", value: "\(PlacesModel.text(of: geo).latitude), \(PlacesModel.text(of: geo).longitude)")
                    }
                    if !body.notes.isEmpty {
                        Text(body.notes)
                    }
                    ObjectByline(object: venue, author: places.authorName(venue))
                }
                Section("What the group says") {
                    FeedbackView(model: places, target: venue.id)
                }
                ErrorBanner(message: places.lastError)
            }
        }
        .navigationTitle(venue?.body.venue?.name ?? "Recommendation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if places.context.canWrite, venue != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Edit", systemImage: "pencil") { editing = true }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task {
                                try? await places.delete(venueId)
                                dismiss()
                            }
                        }
                    } label: {
                        Label("Recommendation", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $editing) {
            VenueForm(places: places, existing: venue)
        }
    }
}

/// The form of a venue, new or existing.
private struct VenueForm: View {
    let places: PlacesModel
    let existing: ObjectView?
    @State private var name: String
    @State private var category: VenueCategory
    @State private var address: String
    @State private var url: String
    @State private var notes: String
    @State private var latitude: String
    @State private var longitude: String
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(places: PlacesModel, existing: ObjectView?) {
        self.places = places
        self.existing = existing
        let venue = existing?.body.venue
        let position = venue?.geo.map(PlacesModel.text(of:))
        _latitude = State(initialValue: position?.latitude ?? "")
        _longitude = State(initialValue: position?.longitude ?? "")
        _name = State(initialValue: venue?.name ?? "")
        _category = State(initialValue: venue?.category ?? .bar)
        _address = State(initialValue: venue?.address ?? "")
        _url = State(initialValue: venue?.url ?? "")
        _notes = State(initialValue: venue?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    Picker("Kind", selection: $category) {
                        ForEach(PlacesModel.categories, id: \.self) { category in
                            Text(PlacesModel.title(of: category)).tag(category)
                        }
                    }
                    TextField("Address", text: $address, axis: .vertical)
                    TextField("Website", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    TextField("Latitude, like 52.3702", text: $latitude)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    TextField("Longitude, like 4.8952", text: $longitude)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                } header: {
                    Text("Position")
                } footer: {
                    Text("Optional. There is no map to pick the place on yet; these put it there once there is.")
                }
                Section {
                    TextField("Why go there", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                } header: {
                    Text("Notes")
                } footer: {
                    if let problem {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(existing == nil ? "New recommendation" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let geo: Geo?
                        switch PlacesModel.position(latitude: latitude, longitude: longitude) {
                        case let .success(position):
                            geo = position
                        case let .failure(why):
                            problem = why.message
                            return
                        }
                        Task {
                            let trimmed = (name.trimmingCharacters(in: .whitespacesAndNewlines), address.trimmingCharacters(in: .whitespacesAndNewlines), url.trimmingCharacters(in: .whitespacesAndNewlines), notes.trimmingCharacters(in: .whitespacesAndNewlines))
                            do {
                                if let existing {
                                    try await places.update(existing.id, name: trimmed.0, category: category, address: trimmed.1, url: trimmed.2, notes: trimmed.3, geo: geo)
                                } else {
                                    _ = try await places.addVenue(name: trimmed.0, category: category, address: trimmed.1, url: trimmed.2, notes: trimmed.3, geo: geo)
                                }
                                dismiss()
                            } catch {
                                problem = places.lastError
                            }
                        }
                    }
                }
            }
        }
    }
}
