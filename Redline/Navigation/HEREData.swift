import CoreLocation
import Foundation
import MapKit

// MARK: - Key

/// The driver's own HERE API key (free Base plan), typed in Settings and kept in this iPhone's Keychain. It is
/// never logged or included in a backup, and goes to HERE only.
enum HEREKey {
    private static let service = "com.redline.telemetry.personal.here"
    private static let account = "api-key"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// A HERE REST API key is about 43 URL safe characters.
    static func normalized(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard (20...120).contains(key.count), key.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return key
    }

    static func read() -> String? {
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-Redline") }) { return nil }
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String?) -> Bool {
        let removed = SecItemDelete(query as CFDictionary)
        guard let key else { return removed == errSecSuccess || removed == errSecItemNotFound }
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - Flexible polyline

/// HERE's flexible polyline encoding, decoded to coordinates. Third dimension values are skipped.
enum FlexiblePolyline {
    private static let table: [Character: Int] = {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })
    }()

    static func decode(_ encoded: String) -> [CLLocationCoordinate2D]? {
        var values: [Int] = []
        var current = 0, shift = 0
        for character in encoded {
            guard let value = table[character] else { return nil }
            current |= (value & 0x1F) << shift
            if value & 0x20 != 0 {
                shift += 5
                guard shift < 60 else { return nil }
            } else {
                values.append(current)
                current = 0
                shift = 0
            }
        }
        guard values.count >= 2, values[0] == 1 else { return nil }
        let header = values[1]
        let precision = Double(header & 15)
        let third = (header >> 4) & 7
        let stride = third == 0 ? 2 : 3
        let factor = pow(10, precision)
        func signed(_ value: Int) -> Int { value & 1 != 0 ? ~(value >> 1) : value >> 1 }
        var coordinates: [CLLocationCoordinate2D] = []
        var lat = 0, lng = 0
        var index = 2
        while index + 1 < values.count {
            lat += signed(values[index])
            lng += signed(values[index + 1])
            coordinates.append(CLLocationCoordinate2D(latitude: Double(lat) / factor, longitude: Double(lng) / factor))
            index += stride
        }
        return coordinates
    }
}

// MARK: - Speed limits

/// One stretch of road with the legal limit HERE gives for it, in the direction it was driven.
struct HERELimitSegment: Codable, Equatable, Sendable {
    var points: [[Double]]
    var mph: Int

    var coordinates: [CLLocationCoordinate2D] { points.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) } }
}

enum HERESpeedLimits {
    /// Splits a route section's polyline by its speed limit spans. Spans carry `offset` into the polyline and
    /// `maxSpeed` (or the older `speedLimit`) in meters per second; a span without one has no known limit.
    static func segments(polyline: [CLLocationCoordinate2D], spans: [[String: Any]]) -> [HERELimitSegment] {
        var output: [HERELimitSegment] = []
        for (index, span) in spans.enumerated() {
            guard let start = span["offset"] as? Int, start < polyline.count else { continue }
            let end = index + 1 < spans.count ? min(polyline.count - 1, (spans[index + 1]["offset"] as? Int) ?? polyline.count - 1)
                                              : polyline.count - 1
            guard end > start else { continue }
            let speed = (span["maxSpeed"] as? Double) ?? (span["speedLimit"] as? Double)
            guard let speed, speed > 0, speed < 70 else { continue }
            let mph = Int((speed * 2.236_936).rounded() / 5) * 5
            guard (5...85).contains(mph) else { continue }
            let points = polyline[start...end].map { [$0.latitude, $0.longitude] }
            output.append(HERELimitSegment(points: points, mph: mph))
        }
        return output
    }

    /// Asks HERE for the limits along the drive from `origin` to `destination`: one routing transaction.
    static func fetch(from origin: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D, key: String) async -> [HERELimitSegment] {
        for attribute in ["maxSpeed", "speedLimit"] {
            var parts = URLComponents(string: "https://router.hereapi.com/v8/routes")!
            parts.queryItems = [
                .init(name: "transportMode", value: "car"),
                .init(name: "origin", value: "\(origin.latitude),\(origin.longitude)"),
                .init(name: "destination", value: "\(destination.latitude),\(destination.longitude)"),
                .init(name: "return", value: "polyline"),
                .init(name: "spans", value: attribute),
                .init(name: "apiKey", value: key),
            ]
            guard let url = parts.url, let (data, response) = try? await URLSession.shared.data(from: url) else { return [] }
            if (response as? HTTPURLResponse)?.statusCode == 400 { continue }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let routes = object["routes"] as? [[String: Any]], let sections = routes.first?["sections"] as? [[String: Any]] else { return [] }
            var output: [HERELimitSegment] = []
            for section in sections {
                guard let encoded = section["polyline"] as? String, let line = FlexiblePolyline.decode(encoded),
                      let spans = section["spans"] as? [[String: Any]] else { continue }
                output += segments(polyline: line, spans: spans)
            }
            return output
        }
        return []
    }
}

/// HERE speed limits kept on this iPhone, by 0.01 degree tile, so a road driven once keeps its limit for later
/// drives, routes or not. Capped in size; the oldest tiles go first.
@MainActor
final class HERELimitCache {
    static let shared = HERELimitCache()
    private var tiles: [String: [HERELimitSegment]] = [:]
    private var order: [String] = []
    private let file: URL?
    private let maxTiles = 4_000

    init(file: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("here-speed-limits.json")) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: [HERELimitSegment]].self, from: data) {
            tiles = saved
            order = Array(saved.keys)
        }
    }

    static func tile(_ coordinate: CLLocationCoordinate2D) -> String {
        "\(Int((coordinate.latitude * 100).rounded(.down))):\(Int((coordinate.longitude * 100).rounded(.down)))"
    }

    /// Every tile a stretch passes through, long straight edges included, not just the tiles of its points.
    static func tiles(along points: [CLLocationCoordinate2D]) -> Set<String> {
        var keys = Set(points.map(tile))
        for (a, b) in zip(points, points.dropFirst()) {
            let steps = Int((max(abs(b.latitude - a.latitude), abs(b.longitude - a.longitude)) / 0.004).rounded(.up))
            guard steps > 1 else { continue }
            for step in 1..<steps {
                let t = Double(step) / Double(steps)
                keys.insert(tile(CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                                        longitude: a.longitude + (b.longitude - a.longitude) * t)))
            }
        }
        return keys
    }

    /// The car's tile and its eight neighbours, so a road just across a tile edge is still found.
    static func nearbyTiles(_ coordinate: CLLocationCoordinate2D) -> [String] {
        let lat = Int((coordinate.latitude * 100).rounded(.down)), lon = Int((coordinate.longitude * 100).rounded(.down))
        return (-1...1).flatMap { dy in (-1...1).map { dx in "\(lat + dy):\(lon + dx)" } }
    }

    func store(_ segments: [HERELimitSegment]) {
        guard !segments.isEmpty else { return }
        for segment in segments {
            let keys = Self.tiles(along: segment.coordinates)
            for key in keys {
                var list = tiles[key] ?? []
                // A newer answer for the same stretch replaces the old one.
                list.removeAll { $0.points.first == segment.points.first && $0.points.last == segment.points.last }
                list.append(segment)
                tiles[key] = Array(list.suffix(400))
                order.removeAll { $0 == key }
                order.append(key)
            }
        }
        while order.count > maxTiles { tiles[order.removeFirst()] = nil }
        save()
    }

    /// The limit of the stored stretch the car is on: within 18 m of it and, when the heading is known, driven
    /// the same way it was stored.
    func limit(at coordinate: CLLocationCoordinate2D, heading: Double?) -> Int? {
        var best: (meters: Double, mph: Int)?
        for segment in Self.nearbyTiles(coordinate).flatMap({ tiles[$0] ?? [] }) {
            let points = segment.coordinates
            guard points.count > 1 else { continue }
            for index in 0..<(points.count - 1) {
                let (meters, along) = Self.distance(from: coordinate, toSegment: points[index], points[index + 1])
                guard meters <= 18, along else { continue }
                if let heading {
                    let bearing = RerouteHeading.bearing(from: points[index], to: points[index + 1])
                    guard RerouteHeading.difference(bearing, heading) <= 50 else { continue }
                }
                if best == nil || meters < best!.meters { best = (meters, segment.mph) }
            }
        }
        return best?.mph
    }

    static func distance(from point: CLLocationCoordinate2D, toSegment a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> (Double, Bool) {
        let p = MKMapPoint(point), start = MKMapPoint(a), end = MKMapPoint(b)
        let dx = end.x - start.x, dy = end.y - start.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return (p.distance(to: start), true) }
        let t = ((p.x - start.x) * dx + (p.y - start.y) * dy) / length
        let clamped = min(1, max(0, t))
        let nearest = MKMapPoint(x: start.x + clamped * dx, y: start.y + clamped * dy)
        return (p.distance(to: nearest), (-0.05...1.05).contains(t))
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(tiles) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
