import CoreLocation
import Foundation
import MapKit

/// The words a place goes by everywhere in the app: its name, else the first line of its address.
enum PlaceName {
    static func display(name: String?, address: String?, fallback: String) -> String {
        if let name = clean(name) { return name }
        if let line = address?.split(separator: ",").first.flatMap({ clean(String($0)) }) { return line }
        return fallback
    }

    /// Display text for a MapKit category: "MKPOICategoryGasStation" reads "Gas Station", "EVCharger" reads "EV Charger".
    static func category(_ category: MKPointOfInterestCategory?) -> String? {
        guard let raw = category?.rawValue else { return nil }
        let words = raw.hasPrefix("MKPOICategory") ? String(raw.dropFirst("MKPOICategory".count)) : raw
        let characters = Array(words)
        var text = ""
        for (index, character) in characters.enumerated() {
            if index > 0, character.isUppercase {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                // A capital starts a word after a lowercase letter, or ends a run of capitals ("EVCharger").
                if previous.isLowercase || (previous.isUppercase && next?.isLowercase == true) { text.append(" ") }
            }
            text.append(character)
        }
        return clean(text)
    }

    static func clean(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 200 else { return nil }
        return text
    }
}

extension NavigationPlace {
    /// "Restaurant", "Gas Station"; nil when Apple gives the place no category.
    var categoryName: String? { PlaceName.category(mapItem.pointOfInterestCategory) }
}

/// Picks the business or point of interest a coordinate belongs to. Pure, so it is tested without the network.
enum PlaceNaming {
    /// A named place this close to the coordinate is the place itself; farther is a neighbour.
    static let radius: CLLocationDistance = 60

    /// The nearest named point of interest within `radius`. A name that only repeats the street address is not a
    /// place name. A `preferred` name (a search result or saved place) wins over a nearer neighbour with another name.
    static func choose(_ items: [MKMapItem], near coordinate: CLLocationCoordinate2D, address: String? = nil,
                       preferred: String? = nil, radius: CLLocationDistance = radius) -> MKMapItem? {
        guard Geo.valid(latitude: coordinate.latitude, longitude: coordinate.longitude) else { return nil }
        let line = address?.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
        let candidates: [(item: MKMapItem, meters: Double)] = items.compactMap { item in
            guard let name = PlaceName.clean(item.name) else { return nil }
            if let line, name.localizedCaseInsensitiveCompare(line) == .orderedSame { return nil }
            let point = item.placemark.coordinate
            guard Geo.valid(latitude: point.latitude, longitude: point.longitude) else { return nil }
            let meters = Geo.distance(coordinate.latitude, coordinate.longitude, point.latitude, point.longitude)
            return meters <= radius ? (item, meters) : nil
        }
        if let preferred = PlaceName.clean(preferred),
           let match = candidates.filter({ $0.item.name?.localizedCaseInsensitiveCompare(preferred) == .orderedSame })
               .min(by: { $0.meters < $1.meters }) {
            return match.item
        }
        return candidates.min { $0.meters < $1.meters }?.item
    }

    /// Coordinates within about 50 m share one cached answer.
    struct Cluster: Hashable {
        let latitude: Int
        let longitude: Int
        init(_ coordinate: CLLocationCoordinate2D) {
            latitude = Int((coordinate.latitude * 2_000).rounded())
            longitude = Int((coordinate.longitude * 2_000 * max(0.1, cos(coordinate.latitude * .pi / 180))).rounded())
        }
    }
}

/// Where named places come from. The app asks Apple; tests answer from fixtures.
@MainActor
protocol PlaceSearching: AnyObject {
    func pointsOfInterest(near coordinate: CLLocationCoordinate2D, radius: CLLocationDistance) async throws -> [MKMapItem]
}

/// Apple's points of interest around a coordinate. One request per uncached cluster, cancelled after 10 s.
@MainActor
final class MapKitPlaceSearch: PlaceSearching {
    func pointsOfInterest(near coordinate: CLLocationCoordinate2D, radius: CLLocationDistance) async throws -> [MKMapItem] {
        let search = MKLocalSearch(request: MKLocalPointsOfInterestRequest(center: coordinate, radius: radius))
        let deadline = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(10)); search.cancel() } catch { }
        }
        defer { deadline.cancel() }
        let response = try await withTaskCancellationHandler {
            try await search.start()
        } onCancel: { Task { @MainActor in search.cancel() } }
        try Task.checkCancellation()
        return response.mapItems
    }
}

/// Names coordinates by the business or point of interest there, with a bounded cache per cluster.
/// A cluster with no named place is remembered too, so a house is not looked up again on every screen.
@MainActor
final class PlaceNamer {
    static let shared = PlaceNamer(search: MapKitPlaceSearch())
    static let cacheLimit = 400

    private let search: PlaceSearching
    private var cache: [PlaceNaming.Cluster: [MKMapItem]] = [:]
    private var order: [PlaceNaming.Cluster] = []
    private(set) var requests = 0

    init(search: PlaceSearching) { self.search = search }

    /// The named place at a coordinate, or nil for an unregistered spot (or when Apple cannot be reached).
    func place(near coordinate: CLLocationCoordinate2D, address: String? = nil, preferred: String? = nil) async -> MKMapItem? {
        guard Geo.valid(latitude: coordinate.latitude, longitude: coordinate.longitude) else { return nil }
        let key = PlaceNaming.Cluster(coordinate)
        let items: [MKMapItem]
        if let cached = cache[key] {
            items = cached
        } else {
            requests += 1
            // A failed request is not cached: the next screen may be online.
            guard let found = try? await search.pointsOfInterest(near: coordinate, radius: PlaceNaming.radius * 2) else { return nil }
            items = found
            remember(found, for: key)
        }
        return PlaceNaming.choose(items, near: coordinate, address: address, preferred: preferred)
    }

    /// The name only.
    func name(near coordinate: CLLocationCoordinate2D, address: String? = nil) async -> String? {
        await place(near: coordinate, address: address).flatMap { PlaceName.clean($0.name) }
    }

    private func remember(_ items: [MKMapItem], for key: PlaceNaming.Cluster) {
        if cache.updateValue(items, forKey: key) == nil { order.append(key) }
        while order.count > Self.cacheLimit { cache[order.removeFirst()] = nil }
    }
}
