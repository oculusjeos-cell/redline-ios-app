import MapKit
import SwiftUI

/// Every saved route and the places visited, for the Trips map and its Places list.
@MainActor @Observable
final class AtlasModel {
    private(set) var routes: [[TripPoint]] = []
    private(set) var places: [AtlasVisits.Place] = []
    private(set) var revision = UUID()
    private(set) var loaded = false
    private(set) var error: String?
    private(set) var rejectedStops = 0

    func load(from store: TripStore) async {
        do {
            let trips = try await store.mapData()
            let task = Task.detached(priority: .userInitiated) { try AtlasVisits.build(trips) }
            let snapshot = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            routes = snapshot.routes; places = snapshot.places; rejectedStops = snapshot.rejectedStops
            revision = UUID(); loaded = true; error = nil
        } catch is CancellationError { return }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    /// What reloads the map: a trip's points, stops or names changing.
    struct TripRevision: Equatable {
        let id: UUID
        let endedAt: Date
        let points: Int
        let stops: Int
        let start: String?
        let end: String?
        init(_ trip: TripSummary) {
            id = trip.id; endedAt = trip.endedAt; points = trip.pointCount; stops = trip.stopCount
            start = trip.startAddress; end = trip.endAddress
        }
    }
}

/// The places you stopped at, with their visits. A place centres the map; it can be named or hidden.
struct AtlasPlacesList: View {
    let model: AtlasModel
    @Binding var focus: RouteMap.MapFocus?
    @Binding var selectedPlace: UUID?
    @Environment(\.cockpit) private var palette
    @AppStorage(AtlasPreferences.key) private var preferenceData = Data()
    @State private var naming: AtlasVisits.Place?
    @State private var name = ""
    @State private var confirmingLookup: AtlasVisits.Place?
    @State private var lookup = AtlasPlaceNameLookup()
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupMessage: String?

    private var preferences: AtlasPreferences { AtlasPreferences(data: preferenceData) }
    private var visiblePlaces: [AtlasVisits.Place] {
        let saved = preferences
        return model.places.filter { saved.entry(for: $0)?.hidden != true }
    }
    var hasHiddenPlaces: Bool {
        let saved = preferences
        return model.places.contains { saved.entry(for: $0)?.hidden == true }
    }

    var body: some View {
        List {
            if hasHiddenPlaces {
                Button {
                    var saved = preferences
                    saved.restoreHidden()
                    preferenceData = saved.data ?? preferenceData
                } label: {
                    Label("Restore hidden places", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.signal)
                }
                .accessibilityIdentifier("atlas.restorePlaces")
                .listRowBackground(palette.surface)
            }
            Section {
                if visiblePlaces.isEmpty {
                    Text("Places show up after you stay somewhere for 3 minutes or more. Traffic stops don't count.")
                        .font(.subheadline).foregroundStyle(palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(visiblePlaces.enumerated()), id: \.element.id) { index, place in
                    placeRow(place, fallback: "Place \(index + 1)")
                }
            } header: {
                Text("\(visiblePlaces.count) \(visiblePlaces.count == 1 ? "place" : "places") · \(model.routes.count) routes")
            } footer: {
                Text("Swipe left to hide a place. Touch and hold to name it.\(model.rejectedStops > 0 ? " \(model.rejectedStops) invalid stop records were left out." : "")")
            }
            .listRowBackground(palette.surface)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .onDisappear { lookupTask?.cancel(); lookup.cancel() }
        .alert("Name place", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Place name", text: $name)
            Button("Cancel", role: .cancel) { naming = nil }
            Button("Save") {
                if let place = naming { update(place, name: name) }
                naming = nil
            }
            .disabled(AtlasVisits.cleanName(name) == nil)
        } message: { Text("Saved on this iPhone. Your recorded trips stay unchanged.") }
        .confirmationDialog("Find this place's name?", isPresented: Binding(
            get: { confirmingLookup != nil }, set: { if !$0 { confirmingLookup = nil } }
        ), titleVisibility: .visible) {
            Button("Find name with Apple") {
                if let place = confirmingLookup { findName(place) }
                confirmingLookup = nil
            }
            Button("Cancel", role: .cancel) { confirmingLookup = nil }
        } message: {
            Text("This sends this place's location to Apple's geocoding service. No trip or route is sent. The returned address is cached on this iPhone.")
        }
        .alert("Place name", isPresented: Binding(get: { lookupMessage != nil }, set: { if !$0 { lookupMessage = nil } })) {
            Button("OK") { lookupMessage = nil }
        } message: { Text(lookupMessage ?? "") }
    }

    private func placeRow(_ place: AtlasVisits.Place, fallback: String) -> some View {
        let title = preferences.entry(for: place)?.name ?? place.address ?? fallback
        let chosen = selectedPlace == place.id
        return Button {
            focus = .init(coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude))
            selectedPlace = place.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen ? "mappin.circle.fill" : "mappin.circle")
                    .font(.title3)
                    .foregroundStyle(chosen ? palette.signal : palette.inkSoft)
                    .frame(minWidth: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(place.visits) \(place.visits == 1 ? "visit" : "visits")")
                        .font(.subheadline).foregroundStyle(palette.inkSoft)
                }
                Spacer(minLength: 0)
                if lookup.resolving == place.id { ProgressView() }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("atlas.place")
        .accessibilityHint("Centers the map. Actions let you name or hide this place.")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .swipeActions(edge: .trailing) { Button("Hide", role: .destructive) { update(place, hidden: true) } }
        .contextMenu {
            Button("Name place", systemImage: "pencil") { name = title; naming = place }
            Button("Find name with Apple", systemImage: "mappin.and.ellipse") { confirmingLookup = place }
                .disabled(lookup.resolving != nil)
            Button("Hide place", systemImage: "eye.slash", role: .destructive) { update(place, hidden: true) }
        }
    }

    private func update(_ place: AtlasVisits.Place, name: String? = nil, hidden: Bool? = nil, automaticName: Bool = false) {
        var saved = preferences
        saved.update(place, name: name, hidden: hidden, automaticName: automaticName)
        preferenceData = saved.data ?? preferenceData
        if hidden == true, selectedPlace == place.id { selectedPlace = nil; focus = nil }
    }

    private func findName(_ place: AtlasVisits.Place) {
        if let name = preferences.entry(for: place)?.name { lookupMessage = name; return }
        guard lookup.resolving == nil else { return }
        lookupTask = Task {
            do {
                let name = try await lookup.name(for: place)
                try Task.checkCancellation()
                update(place, name: name, automaticName: true)
            } catch is CancellationError { return }
            catch { if !Task.isCancelled { lookupMessage = "No address was available. You can name this place yourself and try again later." } }
        }
    }
}
