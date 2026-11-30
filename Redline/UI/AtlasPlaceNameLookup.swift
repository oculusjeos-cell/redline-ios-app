import CoreLocation
import Observation

/// One explicit foreground action, one Apple request. AtlasPreferences caches the result locally.
@MainActor @Observable
final class AtlasPlaceNameLookup {
    private(set) var resolving: UUID?
    private let geocoder = CLGeocoder()

    func cancel() { geocoder.cancelGeocode() }

    func name(for place: AtlasVisits.Place) async throws -> String {
        try await name(latitude: place.latitude, longitude: place.longitude, id: place.id)
    }

    func name(latitude: Double, longitude: Double, id: UUID) async throws -> String {
        guard Geo.valid(latitude: latitude, longitude: longitude) else { throw CLError(.geocodeFoundNoResult) }
        guard resolving == nil else { throw CancellationError() }
        resolving = id
        let deadline = Task { [geocoder] in
            do { try await Task.sleep(for: .seconds(15)); geocoder.cancelGeocode() } catch { }
        }
        defer { deadline.cancel(); resolving = nil }
        let marks = try await withTaskCancellationHandler {
            try await geocoder.reverseGeocodeLocation(CLLocation(latitude: latitude, longitude: longitude))
        } onCancel: { [geocoder] in Task { @MainActor in geocoder.cancelGeocode() } }
        try Task.checkCancellation()
        guard let mark = marks.first else { throw CLError(.geocodeFoundNoResult) }
        let street = [mark.subThoroughfare, mark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let parts = [street.isEmpty ? mark.name : street, mark.locality].compactMap(AtlasVisits.cleanName)
        guard let name = AtlasVisits.cleanName(parts.joined(separator: ", ")) else { throw CLError(.geocodeFoundNoResult) }
        return name
    }
}
