import CoreLocation
import Observation
import SwiftUI

struct MapPinSelection: Identifiable {
    enum Kind { case dropped, parked }
    let id: UUID
    let kind: Kind
    let latitude: Double
    let longitude: Double
    var parkedAt: Date?
    var accuracy: Double?
    var title: String { kind == .parked ? "Parked car" : "Dropped pin" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    init(coordinate: CLLocationCoordinate2D) {
        id = UUID(); kind = .dropped; latitude = coordinate.latitude; longitude = coordinate.longitude
    }
    init(_ parking: ParkedCarLocation) {
        id = parking.id; kind = .parked; latitude = parking.latitude; longitude = parking.longitude
        parkedAt = parking.parkedAt; accuracy = parking.accuracyMeters
    }
    /// The place's name when Apple has one there, else the first line of its address, else the pin's own title.
    func savedPlace(name: String? = nil, address: String?) -> SavedPlace {
        SavedPlace(name: PlaceName.display(name: name, address: address, fallback: title),
                   address: address ?? "", latitude: latitude, longitude: longitude, referenceAccuracyMeters: accuracy)
    }
}

@MainActor @Observable
final class MapPinNames {
    private var values: [String: String] = [:]
    /// The named place Apple found at a pin, kept with its address.
    private var places: [String: NavigationPlace] = [:]
    private var order: [String] = []
    private func key(_ pin: MapPinSelection) -> String? {
        guard Geo.valid(latitude: pin.latitude, longitude: pin.longitude) else { return nil }
        return "\(Int((pin.latitude * 100_000).rounded())):\(Int((pin.longitude * 100_000).rounded()))"
    }
    func name(_ pin: MapPinSelection) -> String? { key(pin).flatMap { values[$0] } }
    func place(_ pin: MapPinSelection) -> NavigationPlace? { key(pin).flatMap { places[$0] } }
    func remember(_ value: String, for pin: MapPinSelection) {
        guard let key = key(pin) else { return }
        order.removeAll { $0 == key }; order.append(key); values[key] = value
        if order.count > 100 {
            let oldest = order.removeFirst()
            values.removeValue(forKey: oldest); places.removeValue(forKey: oldest)
        }
    }
    /// Only a pin whose address is already kept takes a place, so the place leaves with the address.
    func remember(place: NavigationPlace, for pin: MapPinSelection) {
        guard let key = key(pin), values[key] != nil else { return }
        places[key] = place
    }
}

/// A pin's details. In the Map drawer they are the drawer's own content, under its header. While a route is
/// driven the drawer is the trip bar, so the same details open as a sheet.
struct MapPinDetails: View {
    let pin: MapPinSelection
    let names: MapPinNames
    let activeGuidance: Bool
    /// True in the Map drawer, whose header carries the pin's name and the key that closes it.
    var embedded = false
    let save: (SavedPlace) -> Void
    let directions: (SavedPlace) -> Void
    let remove: () -> Void
    /// Opens the trips that ended at this pin. Nil leaves the trip count out.
    var showTrips: ((TripPlaceRoute) -> Void)?
    @Environment(DriveNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.cockpit) private var palette
    @State private var lookup = AtlasPlaceNameLookup()
    @State private var lookupFailed = false
    @State private var lookupTask: Task<Void, Never>?

    private static let privacy = "The address comes from Apple. Only this point is sent, and the pin stays exactly where you put it."

    private var removeTitle: String { pin.kind == .parked ? "Remove parked car pin" : "Remove dropped pin" }

    var body: some View {
        if embedded { drawer } else { sheet }
    }

    private var sheet: some View {
        NavigationStack {
            Form {
                Section {
                    // The same card every place gets. Directions is the action of this sheet and keeps the accent.
                    card(showsTitle: true)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                }
                Section {
                    coordinates
                    if let date = pin.parkedAt { parked(date) }
                    if names.name(pin) == nil, lookupFailed || lookup.resolving != nil { findButton }
                } footer: {
                    Text(Self.privacy)
                }
                Section {
                    Button(removeTitle, role: .destructive, action: remove)
                }
            }
            .navigationTitle(pin.title)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onDisappear { lookupTask?.cancel(); lookup.cancel() }
        }
        .task(id: pin.id) { autoFind() }
        .presentationDetents([.medium, .large])
    }

    /// The same details as plain rows on the drawer's glass.
    private var drawer: some View {
        VStack(alignment: .leading, spacing: 14) {
            card(showsTitle: false)
            VStack(alignment: .leading, spacing: 0) {
                coordinates
                    .padding(.vertical, 12)
                if let date = pin.parkedAt {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                    VStack(alignment: .leading, spacing: 3) { parked(date) }
                        .font(.subheadline)
                        .padding(.vertical, 10)
                }
                // The address is looked up as soon as the pin opens. The row shows only while that runs or
                // after it failed, so a retry is one tap.
                if names.name(pin) == nil, lookupFailed || lookup.resolving != nil {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                    findButton
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                }
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(Self.privacy)
                .font(.footnote)
                .foregroundStyle(palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            Button(role: .destructive, action: remove) {
                Label(removeTitle, systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.signal)
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("navigation.removePin")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: pin.id) { autoFind() }
        .onDisappear { lookupTask?.cancel(); lookup.cancel() }
    }

    /// Fixture launches never reach Apple on their own, so their pins stay as laid out.
    private static let findsOnOpen = !ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Redline") && $0.hasSuffix("Fixture") }

    /// A pin without a known address asks Apple for one in the background as soon as it is shown.
    private func autoFind() {
        guard Self.findsOnOpen, names.name(pin) == nil, !lookupFailed else { return }
        findAddress()
    }

    private func card(showsTitle: Bool) -> some View {
        PlaceCard(content: content, ids: Self.ids, caption: pin.title, directionsDisabled: activeGuidance,
                  note: activeGuidance ? "End the current guidance before starting directions to this pin." : nil,
                  directions: { directions(place) }, save: { save(place) },
                  coordinate: pin.coordinate, showTrips: showTrips, showsTitle: showsTitle)
    }

    private var coordinates: some View {
        Text(String(format: "%.6f, %.6f", pin.latitude, pin.longitude))
            .font(.subheadline.monospacedDigit()).textSelection(.enabled)
            .accessibilityIdentifier("navigation.pinCoordinates")
    }

    @ViewBuilder private func parked(_ date: Date) -> some View {
        Text("Disconnected \(date.formatted(date: .abbreviated, time: .shortened))")
        if let accuracy = pin.accuracy {
            Text("GPS uncertainty about \(Int(max(1, accuracy.rounded(.up)))) m at disconnect.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var findButton: some View {
        Button(action: findAddress) {
            if lookup.resolving != nil { ProgressView("Finding address") }
            else {
                Label {
                    Text("Address not found. Try again")
                        .foregroundStyle(Color.primary)
                } icon: { Image(systemName: "mappin.and.ellipse") }
            }
        }
        .disabled(lookup.resolving != nil)
    }

    /// The pin keeps the identifiers its keys had before the card.
    static let ids = PlaceCardIDs(card: "navigation.pinCard", name: "navigation.pinName",
        category: "navigation.pinCategory", address: "navigation.pinAddress", directions: "navigation.pinDirections",
        call: "navigation.pinCall", website: "navigation.pinWebsite", save: "navigation.savePin", trips: "navigation.pinTrips")

    /// The pin by the name of the place it sits on when Apple has one, else by its address, else by its title.
    static func content(for pin: MapPinSelection, names: MapPinNames) -> PlaceCardContent {
        // The label Apple gave this point: the name of the place there, or a street address for an unnamed spot.
        let label = names.name(pin)
        if let found = names.place(pin) {
            var card = PlaceCardContent(found)
            if card.named {
                if card.address.isEmpty, let label, label.localizedCaseInsensitiveCompare(card.name) != .orderedSame {
                    card.address = label
                }
                return card
            }
        }
        return PlaceCardContent(name: PlaceName.display(name: nil, address: label, fallback: pin.title),
                                named: false, address: label ?? "")
    }

    private var content: PlaceCardContent { Self.content(for: pin, names: names) }

    /// What Save and Directions carry: always the pin's own coordinate.
    private var place: SavedPlace {
        let content = self.content
        return pin.savedPlace(name: content.named ? content.name : nil,
                              address: content.address.isEmpty ? names.name(pin) : content.address)
    }

    private func findAddress() {
        guard lookup.resolving == nil else { return }
        lookupTask = Task {
            do {
                let address = try await lookup.name(latitude: pin.latitude, longitude: pin.longitude, id: pin.id)
                try Task.checkCancellation()
                names.remember(address, for: pin); lookupFailed = false
                // The same press asks for the business or landmark at this point: its category, phone and website.
                // The label goes in as the name, so a place the lookup just named is the one that comes back.
                if let found = await navigation.placeDetails(name: address, address: nil, latitude: pin.latitude,
                                                             longitude: pin.longitude), !Task.isCancelled {
                    names.remember(place: found, for: pin)
                }
            } catch { if !Task.isCancelled { lookupFailed = true } }
        }
    }
}
