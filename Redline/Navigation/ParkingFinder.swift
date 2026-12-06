import CoreLocation
import Foundation
import MapKit

/// Where to leave the car for a place: its own lot or garage, and the drivable entrance into it.
struct ParkingSpot: Equatable, Sendable {
    let name: String
    /// The entrance a car drives in by when HERE knows it, else the lot itself.
    let entrance: CLLocationCoordinate2D
    let source: String
    /// The lot's name says it is the place's own.
    let belongsToPlace: Bool

    static func == (a: ParkingSpot, b: ParkingSpot) -> Bool {
        a.name == b.name && a.entrance.latitude == b.entrance.latitude && a.entrance.longitude == b.entrance.longitude
    }
}

enum ParkingFinder {
    /// How far from the place a lot can be and still be its lot.
    static let radius: CLLocationDistance = 220

    /// Places worth finding parking for: businesses and landmarks, not a house, a street address or a lot.
    static func wantsParking(_ place: NavigationPlace) -> Bool {
        guard let category = place.mapItem.pointOfInterestCategory else { return false }
        return ![.parking, .evCharger, .gasStation, .publicTransport, .airport].contains(category)
    }

    struct Candidate {
        let name: String
        let coordinate: CLLocationCoordinate2D
        let entrance: CLLocationCoordinate2D?
        let source: String
    }

    /// The best lot for a place: one whose name shares a word with the place ("Target Parking" for Target)
    /// first, then the nearest. Lots past the radius never count.
    static func choose(_ candidates: [Candidate], for name: String, near point: CLLocationCoordinate2D) -> ParkingSpot? {
        let words = Set(name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 })
        func distance(_ c: Candidate) -> Double {
            Geo.distance(point.latitude, point.longitude, c.coordinate.latitude, c.coordinate.longitude)
        }
        func owned(_ c: Candidate) -> Bool {
            let lot = Set(c.name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
            return !words.isDisjoint(with: lot)
        }
        let near = candidates.filter { distance($0) <= radius }
        guard let best = near.min(by: { a, b in
            if owned(a) != owned(b) { return owned(a) }
            return distance(a) < distance(b)
        }) else { return nil }
        return ParkingSpot(name: best.name, entrance: best.entrance ?? best.coordinate, source: best.source, belongsToPlace: owned(best))
    }

    static func find(for place: NavigationPlace) async -> ParkingSpot? {
        guard wantsParking(place) else { return nil }
        let point = place.mapItem.placemark.coordinate
        var candidates: [Candidate] = []
        if let key = HEREKey.read() { candidates += await hereLots(near: point, key: key) }
        if candidates.isEmpty { candidates += await appleLots(near: point) }
        return choose(candidates, for: place.title, near: point)
    }

    /// HERE's parking lots and garages around the place, with their drivable entrances (`access`).
    private static func hereLots(near point: CLLocationCoordinate2D, key: String) async -> [Candidate] {
        var parts = URLComponents(string: "https://browse.search.hereapi.com/v1/browse")!
        parts.queryItems = [
            .init(name: "at", value: "\(point.latitude),\(point.longitude)"),
            .init(name: "in", value: "circle:\(point.latitude),\(point.longitude);r=\(Int(radius))"),
            .init(name: "categories", value: "700-7600-0116,700-7600-0322"),
            .init(name: "limit", value: "10"),
            .init(name: "apiKey", value: key),
        ]
        guard let url = parts.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let position = item["position"] as? [String: Double], let lat = position["lat"], let lng = position["lng"] else { return nil }
            let access = (item["access"] as? [[String: Double]])?.first.flatMap { entry -> CLLocationCoordinate2D? in
                guard let lat = entry["lat"], let lng = entry["lng"] else { return nil }
                return CLLocationCoordinate2D(latitude: lat, longitude: lng)
            }
            return Candidate(name: item["title"] as? String ?? "Parking", coordinate: .init(latitude: lat, longitude: lng),
                             entrance: access, source: "HERE")
        }
    }

    /// Apple's parking points of interest around the place. Free, no key.
    private static func appleLots(near point: CLLocationCoordinate2D) async -> [Candidate] {
        let request = MKLocalPointsOfInterestRequest(center: point, radius: radius)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.parking])
        guard let response = try? await MKLocalSearch(request: request).start() else { return [] }
        return response.mapItems.map {
            Candidate(name: $0.name ?? "Parking", coordinate: $0.placemark.coordinate, entrance: nil, source: "Apple Maps")
        }
    }
}
