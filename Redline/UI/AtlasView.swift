import MapKit
import SwiftUI

struct AtlasView: View {
    @Environment(TripStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cockpit) private var palette
    @AppStorage("map.style") private var style: RouteMapStyle = .standard
    @AppStorage("map.pitch") private var pitched = false
    @AppStorage(AtlasPreferences.key) private var preferenceData = Data()
    @State private var layer: RouteMapLayer = .routes
    @State private var revision = UUID()
    @State private var routes: [[TripPoint]] = []
    @State private var places: [AtlasVisits.Place] = []
    @State private var focus: RouteMap.MapFocus?
    @State private var selectedPlace: UUID?
    @State private var loaded = false
    @State private var error: String?
    @State private var rejectedStops = 0
    @State private var naming: AtlasVisits.Place?
    @State private var name = ""
    @State private var confirmingLookup: AtlasVisits.Place?
    @State private var lookup = AtlasPlaceNameLookup()
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupMessage: String?

    private var preferences: AtlasPreferences { AtlasPreferences(data: preferenceData) }
    private var visiblePlaces: [AtlasVisits.Place] {
        let saved = preferences
        return places.filter { saved.entry(for: $0)?.hidden != true }
    }
    private var hasHiddenPlaces: Bool {
        let saved = preferences
        return places.contains { saved.entry(for: $0)?.hidden == true }
    }

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView {
                    Label("Atlas unavailable", systemImage: "exclamationmark.circle")
                } description: { Text(error) } actions: {
                    Button("Try again") { Task { await load() } }
                }
            } else if !loaded {
                ProgressView("Loading routes")
            } else if routes.isEmpty {
                ContentUnavailableView("No routes yet", systemImage: "map",
                                       description: Text("Save a trip with GPS points to start your driving atlas."))
            } else {
                atlas
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.backdrop)
        .navigationTitle("Atlas")
        .toolbar {
            if hasHiddenPlaces {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Restore hidden places", systemImage: "arrow.uturn.backward") {
                        var saved = preferences
                        saved.restoreHidden()
                        preferenceData = saved.data ?? preferenceData
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("atlas.restorePlaces")
                }
            }
        }
        .task(id: store.trips.map(TripRevision.init)) { await load() }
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

    private var atlas: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    VStack(spacing: 14) {
                        CockpitSegments("Map layer", selection: $layer,
                                        options: [RouteMapLayer.routes, RouteMapLayer.heat]) { $0.rawValue }
                            .accessibilityIdentifier("atlas.layer")
                        RouteMap(routes: routes, revision: revision, layer: layer, style: style, pitched: pitched, focus: focus)
                            .frame(height: typeSize.isAccessibilitySize ? 290 : 370)
                            .clipShape(.rect(cornerRadius: 22))
                            .overlay(alignment: .topLeading) {
                                RouteMapControls(style: $style, pitched: $pitched).padding(12)
                            }
                            .accessibilityIdentifier("atlas.map")
                    }
                    .id("atlas.camera")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    legend
                        .listRowInsets(EdgeInsets(top: 14, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                }
                Section {
                    if visiblePlaces.isEmpty {
                        Text("Places appear after at least 3 minutes of recorded stationary time. Short traffic stops and recording gaps do not count as visits.")
                            .font(.subheadline).foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(visiblePlaces.enumerated()), id: \.element.id) { index, place in
                        placeRow(place, fallback: "Recorded place \(index + 1)") {
                            focus = .init(coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude))
                            selectedPlace = place.id
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo("atlas.camera", anchor: .top) }
                        }
                    }
                } header: { Text("Places") } footer: {
                    Text("A return visit needs a recorded departure of at least 150 m. Swipe left to hide a place without deleting trips. Touch and hold to name it.\(rejectedStops > 0 ? " \(rejectedStops) invalid stop records were excluded." : "")")
                }
                .listRowBackground(palette.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }

    private var legend: some View {
        let figures = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return InstrumentSurface {
            if layer == .heat {
                VStack(alignment: .leading, spacing: 10) {
                    InstrumentHeader(title: "Trip density")
                    Capsule()
                        .fill(LinearGradient(colors: [Color(red: 1, green: 0.70, blue: 0.10), Color(red: 1, green: 0.27, blue: 0.10)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(height: 8).accessibilityHidden(true)
                    Text("Light: a few passes. Red: the most travelled parts of your saved routes.")
                        .font(.subheadline).foregroundStyle(palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                figures {
                    InstrumentReadout(title: "Routes on the map", value: routes.count.formatted())
                    InstrumentReadout(title: "Places", value: visiblePlaces.count.formatted())
                }
            }
        }
    }

    private func placeRow(_ place: AtlasVisits.Place, fallback: String, onPick: @escaping () -> Void) -> some View {
        let title = preferences.entry(for: place)?.name ?? place.address ?? fallback
        return Button(action: onPick) {
            HStack(spacing: 12) {
                Image(systemName: selectedPlace == place.id ? "mappin.circle.fill" : "mappin")
                    .foregroundStyle(selectedPlace == place.id ? palette.signal : palette.inkSoft)
                    .frame(minWidth: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(palette.ink)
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
        .accessibilityAddTraits(selectedPlace == place.id ? .isSelected : [])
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

    private func load() async {
        do {
            let trips = try await store.mapData()
            let task = Task.detached(priority: .userInitiated) { try AtlasVisits.build(trips) }
            let snapshot = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            routes = snapshot.routes; places = snapshot.places; rejectedStops = snapshot.rejectedStops
            revision = UUID(); selectedPlace = nil; focus = nil; loaded = true; error = nil
        } catch is CancellationError { return }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private struct TripRevision: Equatable {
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
