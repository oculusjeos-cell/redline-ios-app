import Foundation

enum EndpointName {
    static func clean(_ value: String?, address: String?) -> String? {
        guard let value else { return nil }
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200 else { return nil }
        let line = address?.split(separator: ",").first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let line, name.localizedCaseInsensitiveCompare(line) == .orderedSame { return nil }
        return name
    }

    /// areasOfInterest belongs to the reverse-geocoded endpoint placemark. Multiple names,
    /// a distant representative coordinate or poor endpoint accuracy remain address-only.
    /// `placemark.name` is deliberately not an input: it often repeats a street address.
    static func associated(areas: [String], street: String?, address: String?, point: TripPoint,
                           latitude: Double?, longitude: Double?) -> String? {
        guard let latitude, let longitude, Geo.valid(latitude: latitude, longitude: longitude),
              Geo.valid(latitude: point.latitude, longitude: point.longitude),
              point.horizontalAccuracy.isFinite, (0...25).contains(point.horizontalAccuracy),
              Geo.distance(point.latitude, point.longitude, latitude, longitude) + point.horizontalAccuracy <= 25 else { return nil }
        let names = areas.compactMap { clean($0, address: address) }
        guard names.count == 1, let name = names.first else { return nil }
        if let street, name.localizedCaseInsensitiveCompare(street.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame { return nil }
        return name
    }
}
