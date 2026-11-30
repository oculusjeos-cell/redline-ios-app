import CoreLocation
import Foundation
import Security

/// The road alert nearest ahead of the car, for the on-route banner.
struct RoadAlertAhead {
    let alert: NavigationAlert
    let meters: Double
}

/// A point alert placed on the active route, measured once per route or per incident poll.
struct RouteAlertPoint {
    let key: String
    let item: NavigationAlert
    let along: Double
    let voiceAllowed: Bool
}

enum RouteAlertProjection {
    /// Meters along the route where the point sits, or nil when it is off the route or faces the other way.
    /// `axisOnly` accepts either direction of the road's axis, for camera directions whose meaning varies by mapper.
    static func along(_ coordinate: CLLocationCoordinate2D, direction: Double?, axisOnly: Bool,
                      route: DrivingRoute, maxOffset: Double) -> Double? {
        guard let match = route.geometry.match(coordinate, heading: direction, undirected: axisOnly),
              match.offsetFromLine <= maxOffset else { return nil }
        if let direction {
            let angle = NavigationLine.angle(direction, match.heading)
            if axisOnly ? min(angle, 180 - angle) > 35 : angle > 45 { return nil }
        }
        return match.distanceAlong
    }
}

// MARK: - Speed cameras along a route (OpenStreetMap)

/// Fixed speed cameras along a whole route from one OpenStreetMap query per route, sent to the usual Overpass
/// hosts only (the alternate server consent covers nearby lookups, not a route). The query covers the route
/// without its first and last 300 m, in boxes snapped outward to a 0.001 degree grid, so the exact start and
/// end of a trip are not sent.
enum RouteCameraLookup {
    static let trimMeters = 300.0
    static let chunkMeters = 3_000.0
    static let maxBoxes = 150
    static let maxBytes = 2_000_000

    struct Box: Equatable {
        let south: Double
        let west: Double
        let north: Double
        let east: Double
    }

    /// One key per route shape: a reroute to the same place along the same roads reuses the answer.
    static func key(for line: NavigationLine) -> String? {
        guard let start = line.coordinate(at: 0), let end = line.coordinate(at: line.length) else { return nil }
        let locale = Locale(identifier: "en_US_POSIX")
        let points = [start.latitude, start.longitude, end.latitude, end.longitude]
            .map { String(format: "%.3f", locale: locale, $0) }.joined(separator: ",")
        return "\(points)/\(Int(line.length / 500))"
    }

    static func boxes(along line: NavigationLine) -> [Box] {
        let start = trimMeters
        let end = line.length - trimMeters
        guard end - start >= 200 else { return [] }
        var boxes: [Box] = []
        var from = start
        while from < end && boxes.count < maxBoxes {
            let to = min(end, from + chunkMeters)
            var points: [CLLocationCoordinate2D] = []
            var meters = from
            while meters < to {
                if let point = line.coordinate(at: meters) { points.append(point) }
                meters += 100
            }
            if let point = line.coordinate(at: to) { points.append(point) }
            from = to
            guard let first = points.first else { continue }
            var south = first.latitude, north = first.latitude, west = first.longitude, east = first.longitude
            for point in points {
                south = min(south, point.latitude)
                north = max(north, point.latitude)
                west = min(west, point.longitude)
                east = max(east, point.longitude)
            }
            // About 90 m of margin covers a camera beside the carriageway and the chord between samples.
            let latitudePad = 0.0009
            let longitudePad = 0.0009 / max(0.1, cos((south + north) / 2 * .pi / 180))
            let box = Box(south: max(-85, ((south - latitudePad) * 1_000).rounded(.down) / 1_000),
                          west: ((west - longitudePad) * 1_000).rounded(.down) / 1_000,
                          north: min(85, ((north + latitudePad) * 1_000).rounded(.up) / 1_000),
                          east: ((east + longitudePad) * 1_000).rounded(.up) / 1_000)
            // A box across the antimeridian would span the globe in Overpass bbox order.
            guard box.west >= -180, box.east <= 180, box.east - box.west < 180 else { continue }
            if boxes.last != box { boxes.append(box) }
        }
        return boxes
    }

    static func query(_ boxes: [Box], serverTimeout: Int) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        func value(_ number: Double) -> String { String(format: "%.3f", locale: locale, number) }
        let parts = boxes.map { "node[highway=speed_camera](\(value($0.south)),\(value($0.west)),\(value($0.north)),\(value($0.east)));" }
        return "[out:json][timeout:\(serverTimeout)];(\(parts.joined()));out body;"
    }

    /// Form body for a POST, so a long route never makes an oversized URL.
    static func formBody(_ query: String) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data("data=\(query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")".utf8)
    }

    static func parse(_ data: Data) throws -> [PostedRoadData.Camera] {
        var seen = Set<Int64>()
        return try PostedRoadData.parse(data).cameras.filter { seen.insert($0.nodeID).inserted }
    }

    static func fetch(_ boxes: [Box], session: URLSession) async throws -> [PostedRoadData.Camera] {
        guard !boxes.isEmpty else { return [] }
        var lastError: Error = NavigationSourceError.unavailable
        for endpoint in NavigationRoadProvider.endpoints(allowAlternateServer: false) {
            try Task.checkCancellation()
            guard let url = URL(string: endpoint.url) else { continue }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = formBody(query(boxes, serverTimeout: 15))
            do { return try parse(try await NavigationNetwork.response(request, session: session, maxBytes: maxBytes)) }
            catch let error as URLError where error.code == .notConnectedToInternet || error.code == .cancelled { throw error }
            catch { lastError = error }
        }
        throw lastError
    }
}

// MARK: - Traffic incidents along a route

/// A crash, closure, hazard or road work reported by a traffic provider along its own route to the destination.
struct RouteIncident: Sendable {
    let id: String
    let kind: NavigationAlert.Kind
    let title: String
    let detail: String
    let coordinate: CLLocationCoordinate2D
    /// Direction of travel where the incident starts, when the provider's geometry shows it.
    let heading: Double?
}

enum IncidentProviderFailure: Error, Equatable {
    /// The provider refused the credentials. Polling stops until they change.
    case unauthorized
    /// The provider found no route or could not use the request.
    case noRoute
    case rateLimited
    case unavailable
}

/// Where traffic incidents come from. Mapbox today; TomTom or a state 511 feed can replace it without UI changes.
/// Incidents are shown live only: they are never cached to disk or written into trip history.
protocol IncidentProvider: Sendable {
    /// Shown as the alert source.
    var name: String { get }
    func incidents(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D, session: URLSession) async throws -> [RouteIncident]
}

/// Mapbox Directions, driving-traffic profile: incidents along Mapbox's own route from the car to the destination.
/// Only incidents that also lie on the active Apple Maps route are shown.
///
/// TODO: release builds must not use a pasted token. Mapbox's terms want the app owned by the token holder,
/// a commercial license for in-vehicle use and the Mapbox Mobile SDK as the means of access. A release build
/// uses a developer-held token through the Mapbox SDK, or another provider behind `IncidentProvider`.
struct MapboxIncidentProvider: IncidentProvider {
    let token: String
    var name: String { "Mapbox" }
    static let maxBytes = 4_000_000

    func incidents(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D, session: URLSession) async throws -> [RouteIncident] {
        guard let request = Self.request(from: start, to: end, token: token) else { throw IncidentProviderFailure.noRoute }
        let body: Data
        let status: Int
        do {
            let (data, response) = try await session.data(for: request)
            body = data
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            // The error's URL carries the token: it is dropped here, never shown or logged.
            throw IncidentProviderFailure.unavailable
        }
        guard body.count <= Self.maxBytes else { throw IncidentProviderFailure.unavailable }
        return try Self.parse(body, status: status, now: Date())
    }

    /// Two coordinates and no via points, so the answer has one leg and incident indices point into its geometry.
    static func request(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D, token: String) -> URLRequest? {
        guard CLLocationCoordinate2DIsValid(start), CLLocationCoordinate2DIsValid(end) else { return nil }
        let locale = Locale(identifier: "en_US_POSIX")
        func pair(_ point: CLLocationCoordinate2D) -> String {
            String(format: "%.5f,%.5f", locale: locale, point.longitude, point.latitude)
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.mapbox.com"
        components.path = "/directions/v5/mapbox/driving-traffic/\(pair(start));\(pair(end))"
        components.queryItems = [URLQueryItem(name: "alternatives", value: "false"),
                                 URLQueryItem(name: "geometries", value: "geojson"),
                                 URLQueryItem(name: "overview", value: "full"),
                                 URLQueryItem(name: "access_token", value: token)]
        guard let url = components.url else { return nil }
        return URLRequest(url: url, timeoutInterval: 15)
    }

    private static let kinds: [String: (NavigationAlert.Kind, String)] = [
        "accident": (.hazard, "Crash"),
        "road_closure": (.hazard, "Road closed"),
        "construction": (.roadwork, "Road work"),
        "lane_restriction": (.roadwork, "Lane closed"),
        "disabled_vehicle": (.hazard, "Stalled vehicle"),
        "road_hazard": (.hazard, "Road hazard"),
        "weather": (.weather, "Weather hazard")
    ]

    /// Every field is optional: a malformed incident is skipped, not the whole answer. Congestion and
    /// informational types are left to the map's traffic layer.
    static func parse(_ body: Data, status: Int, now: Date) throws -> [RouteIncident] {
        switch status {
        case 200...299: break
        case 401, 403: throw IncidentProviderFailure.unauthorized
        case 422: throw IncidentProviderFailure.noRoute
        case 429: throw IncidentProviderFailure.rateLimited
        default: throw IncidentProviderFailure.unavailable
        }
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw IncidentProviderFailure.unavailable
        }
        switch root["code"] as? String {
        case "Ok": break
        case "NoRoute", "NoSegment": throw IncidentProviderFailure.noRoute
        default: throw IncidentProviderFailure.unavailable
        }
        guard let route = (root["routes"] as? [[String: Any]])?.first else { throw IncidentProviderFailure.noRoute }
        let raw = ((route["geometry"] as? [String: Any])?["coordinates"] as? [[Double]]) ?? []
        let geometry = raw.compactMap { point -> CLLocationCoordinate2D? in
            guard point.count >= 2 else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: point[1], longitude: point[0])
            return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
        }
        let legs = route["legs"] as? [[String: Any]] ?? []
        // Indices point into the leg's geometry. With one leg that is the route geometry.
        let indexable = legs.count == 1 && geometry.count == raw.count
        let dates = NavigationNetwork.DateParser()
        var output: [RouteIncident] = []
        var seen = Set<String>()
        for leg in legs {
            for incident in leg["incidents"] as? [[String: Any]] ?? [] {
                guard let rawID = incident["id"], let type = incident["type"] as? String,
                      let mapped = kinds[type] else { continue }
                var kind = mapped.0
                var title = mapped.1
                let id = String(describing: rawID)
                guard !id.isEmpty, seen.insert(id).inserted else { continue }
                if let ends = dates.parse(incident["end_time"] as? String), ends <= now { continue }
                if let starts = dates.parse(incident["start_time"] as? String), starts > now { continue }
                if incident["closed"] as? Bool == true { (kind, title) = (.hazard, "Road closed") }

                var coordinate: CLLocationCoordinate2D?
                var heading: Double?
                if indexable, let index = incident["geometry_index_start"] as? Int, geometry.indices.contains(index) {
                    coordinate = geometry[index]
                    if index + 1 < geometry.count {
                        heading = NavigationLine.heading(from: geometry[index], to: geometry[index + 1])
                    } else if index > 0 {
                        heading = NavigationLine.heading(from: geometry[index - 1], to: geometry[index])
                    }
                } else if let south = incident["south"] as? Double, let west = incident["west"] as? Double,
                          let north = incident["north"] as? Double, let east = incident["east"] as? Double {
                    let center = CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2)
                    coordinate = CLLocationCoordinate2DIsValid(center) ? center : nil
                }
                guard let coordinate else { continue }

                let roads = (incident["affected_road_names"] as? [String] ?? []).joined(separator: ", ")
                let words = [incident["description"] as? String, incident["sub_type_description"] as? String, roads]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
                output.append(RouteIncident(id: id, kind: kind, title: title,
                                            detail: NavigationNetwork.text(words ?? "Reported by Mapbox traffic"),
                                            coordinate: coordinate, heading: heading))
                if output.count >= 60 { return output }
            }
        }
        return output
    }
}

// MARK: - Developer token for the Mapbox provider

/// A developer-only convenience for sideloaded builds: the token is typed on the iPhone and kept in its Keychain.
/// It is never logged, committed, sent anywhere but Mapbox, or included in a backup.
enum MapboxToken {
    enum Update: Equatable {
        case saved
        case removed
        case rejected(String)
        case notSaved
    }

    /// A trimmed public token, or nil. Secret (sk.) tokens never belong on a phone.
    static func normalized(_ raw: String) -> String? {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        guard token.hasPrefix("pk."), (20...1_000).contains(token.count),
              token.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return token
    }

    static func rejection(for raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("sk.")
            ? "Use a public token that starts with pk., not a secret token."
            : "A Mapbox public token starts with pk."
    }
}

@MainActor
protocol MapboxTokenStore: AnyObject {
    func read() -> String?
    /// Saves the token, or removes it for nil. Returns false when the store refused.
    func save(_ token: String?) -> Bool
}

@MainActor
final class MemoryMapboxTokenStore: MapboxTokenStore {
    private var token: String?
    init(token: String? = nil) { self.token = token }
    func read() -> String? { token }
    func save(_ token: String?) -> Bool { self.token = token; return true }
}

@MainActor
final class KeychainMapboxTokenStore: MapboxTokenStore {
    private let service = "com.redline.telemetry.personal.mapbox"
    private let account = "developer-token"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// Any Keychain error, such as -34018 on an unsigned simulator build, reads as no token.
    func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String?) -> Bool {
        let removed = SecItemDelete(query as CFDictionary)
        guard let token else { return removed == errSecSuccess || removed == errSecItemNotFound }
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        // Readable while guidance runs with the phone locked, never synced or restored to another device.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
