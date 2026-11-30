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
    func savedPlace(address: String?) -> SavedPlace {
        SavedPlace(name: address?.split(separator: ",").first.map(String.init) ?? title,
                   address: address ?? "", latitude: latitude, longitude: longitude, referenceAccuracyMeters: accuracy)
    }
}

@MainActor @Observable
final class MapPinNames {
    private var values: [String: String] = [:]
    private var order: [String] = []
    private func key(_ pin: MapPinSelection) -> String? {
        guard Geo.valid(latitude: pin.latitude, longitude: pin.longitude) else { return nil }
        return "\(Int((pin.latitude * 100_000).rounded())):\(Int((pin.longitude * 100_000).rounded()))"
    }
    func name(_ pin: MapPinSelection) -> String? { key(pin).flatMap { values[$0] } }
    func remember(_ value: String, for pin: MapPinSelection) {
        guard let key = key(pin) else { return }
        order.removeAll { $0 == key }; order.append(key); values[key] = value
        if order.count > 100 { values.removeValue(forKey: order.removeFirst()) }
    }
}

struct MapPinDetails: View {
    let pin: MapPinSelection
    let names: MapPinNames
    let activeGuidance: Bool
    let save: (SavedPlace) -> Void
    let directions: (SavedPlace) -> Void
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var lookup = AtlasPlaceNameLookup()
    @State private var lookupFailed = false
    @State private var lookupTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { directions(pin.savedPlace(address: names.name(pin))) } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") }
                        .disabled(activeGuidance).accessibilityIdentifier("navigation.pinDirections")
                    Button { save(pin.savedPlace(address: names.name(pin))) } label: {
                        // Directions is the action of this sheet and keeps the accent. The other keys read in ink.
                        Label { Text("Save place").foregroundStyle(Color.primary) } icon: { Image(systemName: "star") }
                    }
                        .accessibilityIdentifier("navigation.savePin")
                    if activeGuidance { Text("End the current guidance before starting directions to this pin.").font(.footnote).foregroundStyle(.secondary) }
                }
                Section {
                    if let address = names.name(pin) { Text(address).fixedSize(horizontal: false, vertical: true) }
                    Text(String(format: "%.6f, %.6f", pin.latitude, pin.longitude))
                        .font(.subheadline.monospacedDigit()).textSelection(.enabled)
                        .accessibilityIdentifier("navigation.pinCoordinates")
                    if let date = pin.parkedAt {
                        Text("Disconnected \(date.formatted(date: .abbreviated, time: .shortened))")
                        if let accuracy = pin.accuracy { Text("GPS uncertainty about \(Int(max(1, accuracy.rounded(.up)))) m at disconnect.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    if names.name(pin) == nil {
                        Button(action: findAddress) {
                            if lookup.resolving != nil { ProgressView("Finding address") }
                            else {
                                Label {
                                    Text(lookupFailed ? "Try finding address with Apple again" : "Find address with Apple")
                                        .foregroundStyle(Color.primary)
                                } icon: { Image(systemName: "mappin.and.ellipse") }
                            }
                        }
                        .disabled(lookup.resolving != nil)
                    }
                } footer: {
                    Text("The pin keeps the selected coordinate. An Apple address is a label, not a correction to its location. Finding an address sends only this point to Apple's geocoding service.")
                }
                Section {
                    Button(pin.kind == .parked ? "Remove parked car pin" : "Remove dropped pin", role: .destructive, action: remove)
                }
            }
            .navigationTitle(pin.title)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onDisappear { lookupTask?.cancel(); lookup.cancel() }
        }
        .presentationDetents([.medium, .large])
    }
    private func findAddress() {
        guard lookup.resolving == nil else { return }
        lookupTask = Task {
            do {
                let address = try await lookup.name(latitude: pin.latitude, longitude: pin.longitude, id: pin.id)
                try Task.checkCancellation()
                names.remember(address, for: pin); lookupFailed = false
            } catch { if !Task.isCancelled { lookupFailed = true } }
        }
    }
}
