import CoreLocation
import Foundation

enum NavigationSourceError: Error {
    case unavailable
}

struct RoadMatch {
    let id: Int64?
    let limit: PostedSpeedLimit?
    let heading: Double?
    let coordinate: CLLocationCoordinate2D
}

struct PostedRoadData {
    struct Road {
        enum Source: String {
            case openStreetMap = "OpenStreetMap"
            case floridaDOT = "Florida DOT"
        }

        let id: Int64
        let tags: [String: String]
        let geometry: NavigationLine
        var source: Source = .openStreetMap
        var nodeIDs: [Int64] = []
        var points: [CLLocationCoordinate2D] = []

        var canUseInventoryReference: Bool {
            let eligible = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "road",
                            "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link"]
            return eligible.contains(tags["highway"] ?? "") && !["no", "private"].contains(tags["access"] ?? "")
                && !tags.keys.contains { $0.hasPrefix("maxspeed") }
        }

        func limit(forward: Bool?) -> PostedSpeedLimit? {
            guard tags["maxspeed:variable"] == nil, tags["maxspeed:lanes"] == nil,
                  tags["maxspeed:lanes:forward"] == nil, tags["maxspeed:lanes:backward"] == nil,
                  tags["maxspeed:conditional"] == nil else { return nil }
            let base = Self.parseLimit(tags["maxspeed"])
            func limit(in direction: String) -> Int? {
                if tags["maxspeed:\(direction):conditional"] != nil { return nil }
                if let value = tags["maxspeed:\(direction)"] { return Self.parseLimit(value) }
                return base
            }
            let forwards = limit(in: "forward")
            let backwards = limit(in: "backward")
            let posted = forward.map { $0 ? forwards : backwards } ?? (forwards == backwards ? forwards : nil)
            return posted.map { PostedSpeedLimit(mph: $0, source: source.rawValue, isInventoryReference: source == .floridaDOT) }
        }

        private static func parseLimit(_ raw: String?) -> Int? {
            guard let raw else { return nil }
            var value = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            // "25mph" is a common compact form of "25 mph".
            if value.hasSuffix("mph"), let digit = value.dropLast(3).last, digit.isNumber {
                value = String(value.dropLast(3)) + " mph"
            }
            let pieces = value.split(whereSeparator: \.isWhitespace)
            guard let first = pieces.first, pieces.count <= 2, let number = Double(first), number.isFinite, (3...200).contains(number) else { return nil }
            if pieces.count == 1 { return Int((number / 1.609344).rounded()) }
            if pieces[1] == "mph", number <= 130 { return Int(number.rounded()) }
            if ["km/h", "kph", "kmh"].contains(String(pieces[1])) { return Int((number / 1.609344).rounded()) }
            return nil
        }
    }

    struct Camera {
        let nodeID: Int64
        let coordinate: CLLocationCoordinate2D
        let heading: Double?
        let id = UUID()
    }

    let roads: [Road]
    let cameras: [Camera]
    var controls: [NavigationRoadControl] = []
    var transportHost: String? = nil
    var hasFloridaInventory: Bool { roads.contains { $0.source == .floridaDOT } }
    var isFloridaInventory: Bool { !roads.isEmpty && roads.allSatisfy { $0.source == .floridaDOT } }
    var hasPotentialInventorySupplement: Bool { roads.contains { $0.source == .openStreetMap && $0.canUseInventoryReference } }

    private struct MatchCandidate {
        let score: Double
        let road: Road
        let limit: PostedSpeedLimit?
        let heading: Double?
        let match: NavigationLine.Match
    }

    func match(_ coordinate: CLLocationCoordinate2D, accuracy: Double, heading: Double?) -> RoadMatch? {
        guard (0...24).contains(accuracy) else { return nil }
        var candidates: [MatchCandidate] = []
        for road in roads {
            // The state network omits some parallel local roads. Require a closer, moving fix.
            let stateInventory = road.source == .floridaDOT
            if stateInventory && (accuracy > 7 || heading == nil) { continue }
            guard let match = road.geometry.match(coordinate, heading: heading, undirected: true),
                  match.offsetFromLine <= (stateInventory ? 5 : min(28, max(15, accuracy + 6))) else { continue }
            let angle = heading.map { NavigationLine.angle($0, match.heading) }
            let forward = angle.map { $0 < 90 }
            let deviation = angle.map { min($0, 180 - $0) } ?? 0
            guard deviation <= (stateInventory ? 18 : 36) else { continue }
            if let forward {
                let oneWay = road.tags["oneway"]
                let implied = oneWay == nil && (road.tags["junction"] == "roundabout" || road.tags["highway"] == "motorway")
                if (oneWay == "yes" || oneWay == "1" || oneWay == "true" || implied) && !forward { continue }
                if oneWay == "-1" && forward { continue }
            }
            let roadHeading = forward.map { NavigationLine.normalized(match.heading + ($0 ? 0 : 180)) }
            candidates.append(MatchCandidate(score: match.offsetFromLine + deviation * 0.5, road: road,
                                             limit: road.limit(forward: forward), heading: roadHeading, match: match))
        }

        let mapped = candidates.filter { $0.road.source == .openStreetMap }
        let inventory = candidates.filter { $0.road.source == .floridaDOT }
        if mapped.isEmpty, roads.contains(where: { road in
            road.source == .openStreetMap && (road.geometry.match(coordinate)?.offsetFromLine ?? .infinity) <= 28
        }) { return nil }
        guard let best = (mapped.isEmpty ? inventory : mapped).min(by: { $0.score < $1.score }) else { return nil }
        let pool = best.road.source == .openStreetMap ? mapped : inventory
        let competitors = pool.filter { $0.road.id != best.road.id && $0.score - best.score <= max(5, accuracy * 0.75) }
        var limit = competitors.allSatisfy { $0.limit == best.limit } ? best.limit : nil

        // Supplement an untagged, unambiguous OSM road only when the inventory follows
        // that same centerline on both sides of the fix. Never override conditional or variable tags.
        if best.road.source == .openStreetMap, limit == nil, competitors.isEmpty,
           best.road.canUseInventoryReference,
           best.match.distanceAlong >= 20, best.road.geometry.length - best.match.distanceAlong >= 20 {
            let aligned = inventory.filter { candidate in
                guard let mappedHeading = best.heading, let stateHeading = candidate.heading,
                      NavigationLine.angle(mappedHeading, stateHeading) <= 12,
                      NavigationLine.distance(best.match.coordinate, candidate.match.coordinate) <= 5 else { return false }
                return [-20.0, 20.0].allSatisfy { delta in
                    guard let point = best.road.geometry.coordinate(at: best.match.distanceAlong + delta),
                          let state = candidate.road.geometry.match(point, heading: mappedHeading, undirected: true) else { return false }
                    return state.offsetFromLine <= 5 && min(NavigationLine.angle(mappedHeading, state.heading),
                                                           180 - NavigationLine.angle(mappedHeading, state.heading)) <= 12
                }
            }
            if let first = aligned.first, first.limit != nil, aligned.allSatisfy({ $0.limit == first.limit }) {
                limit = first.limit
            }
        }
        return RoadMatch(id: competitors.isEmpty && best.road.source == .openStreetMap ? best.road.id : nil,
                         limit: limit, heading: best.heading, coordinate: best.match.coordinate)
    }

    static func floridaMayCover(_ coordinate: CLLocationCoordinate2D) -> Bool {
        (24.2...31.1).contains(coordinate.latitude) && (-87.7 ... -79.8).contains(coordinate.longitude)
    }

    static func lookupOSM(near coordinate: CLLocationCoordinate2D, session: URLSession,
                          allowAlternateServer: Bool = false,
                          alternateBudget: Duration = NavigationRoadProvider.alternateTotalBudget) async throws -> PostedRoadData {
        // Quantized centers let nearby fixes share one answer and avoid sending their exact samples.
        let locale = Locale(identifier: "en_US_POSIX")
        let latitude = (coordinate.latitude * 1_000).rounded() / 1_000
        let longitude = (coordinate.longitude * 1_000).rounded() / 1_000
        let longitudeRadius = 0.012 / max(0.1, cos(latitude * .pi / 180))
        func value(_ coordinate: Double) -> String { String(format: "%.3f", locale: locale, coordinate) }
        let area: String
        if abs(longitude) + longitudeRadius < 180 && abs(latitude) < 85 {
            area = [latitude - 0.012, longitude - longitudeRadius, latitude + 0.012, longitude + longitudeRadius]
                .map(value).joined(separator: ",")
        } else {
            area = "around:1250,\(value(latitude)),\(value(longitude))"
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: alternateBudget)
        func fetch(_ endpoint: NavigationRoadProvider.Endpoint) async throws -> PostedRoadData {
            let query = """
            [out:json][timeout:\(endpoint.serverTimeout)][maxsize:33554432];
            (way[highway~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|service|living_street|road|motorway_link|trunk_link|primary_link|secondary_link|tertiary_link)$"](\(area));
            node[highway~"^(speed_camera|stop|traffic_signals)$"](\(area)););
            out body geom;
            """
            var url = URLComponents(string: endpoint.url)!
            url.queryItems = [URLQueryItem(name: "data", value: query)]
            let request = URLRequest(url: url.url!, timeoutInterval: endpoint.timeout)
            let data: Data
            if allowAlternateServer {
                data = try await NavigationRoadProvider.response(request, session: session, remaining: clock.now.duration(to: deadline))
            } else {
                data = try await NavigationNetwork.response(request, session: session, maxBytes: 4_000_000)
            }
            var parsed = try parse(data)
            parsed.transportHost = url.host
            return parsed
        }
        var lastError: Error = NavigationSourceError.unavailable
        for endpoint in NavigationRoadProvider.endpoints(allowAlternateServer: allowAlternateServer) {
            try Task.checkCancellation()
            if allowAlternateServer, clock.now >= deadline { throw URLError(.timedOut) }
            do { return try await fetch(endpoint) }
            catch let error as URLError where error.code == .notConnectedToInternet || error.code == .cancelled { throw error }
            catch { lastError = error }
        }
        throw lastError
    }

    static func lookupFlorida(near coordinate: CLLocationCoordinate2D, session: URLSession) async throws -> PostedRoadData {
        guard floridaMayCover(coordinate) else { throw NavigationSourceError.unavailable }
        let latitude = (coordinate.latitude * 1_000).rounded() / 1_000
        let longitude = (coordinate.longitude * 1_000).rounded() / 1_000
        let radius = 0.012 / max(0.1, cos(latitude * .pi / 180))
        let locale = Locale(identifier: "en_US_POSIX")
        let bounds = [longitude - radius, latitude - 0.012, longitude + radius, latitude + 0.012]
            .map { String(format: "%.3f", locale: locale, $0) }
        guard var endpoint = URLComponents(string: "https://services1.arcgis.com/O1JpcwDW8sjYuddV/arcgis/rest/services/Maximum_Speed_Limit_TDA/FeatureServer/0/query") else {
            throw NavigationSourceError.unavailable
        }
        endpoint.queryItems = [
            URLQueryItem(name: "f", value: "json"), URLQueryItem(name: "where", value: "1=1"),
            URLQueryItem(name: "geometry", value: bounds.joined(separator: ",")),
            URLQueryItem(name: "geometryType", value: "esriGeometryEnvelope"),
            URLQueryItem(name: "inSR", value: "4326"), URLQueryItem(name: "outSR", value: "4326"),
            URLQueryItem(name: "spatialRel", value: "esriSpatialRelIntersects"),
            URLQueryItem(name: "outFields", value: "FID,SPEED,ROAD_SIDE"),
            URLQueryItem(name: "returnGeometry", value: "true"), URLQueryItem(name: "resultRecordCount", value: "400")
        ]
        guard let url = endpoint.url else { throw NavigationSourceError.unavailable }
        let request = URLRequest(url: url, timeoutInterval: 6)
        let data = try await NavigationNetwork.response(request, session: session, maxBytes: 2_000_000)
        return try parseFlorida(data)
    }

    static func parseFlorida(_ data: Data) throws -> PostedRoadData {
        let response = try JSONDecoder().decode(FloridaResponse.self, from: data)
        guard response.exceededTransferLimit != true else { throw NavigationSourceError.unavailable }
        var roads: [Road] = []
        for feature in response.features {
            let attributes = feature.attributes
            guard attributes.FID > 0, let geometry = feature.geometry else { continue }
            var tags: [String: String] = [:]
            if attributes.ROAD_SIDE == "C", let speed = attributes.SPEED, (5...100).contains(speed), speed.rounded() == speed {
                tags["maxspeed"] = "\(Int(speed)) mph"
            }
            // Side-specific records compete with the centerline instead of supplying an assumed direction.
            for path in geometry.paths {
                let points = path.compactMap { point -> CLLocationCoordinate2D? in
                    guard point.count >= 2 else { return nil }
                    let coordinate = CLLocationCoordinate2D(latitude: point[1], longitude: point[0])
                    return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
                }
                guard points.count == path.count, points.count > 1 else { continue }
                roads.append(Road(id: -attributes.FID, tags: tags, geometry: NavigationLine(points), source: .floridaDOT))
            }
        }
        guard !roads.isEmpty || response.features.isEmpty else { throw NavigationSourceError.unavailable }
        return PostedRoadData(roads: roads, cameras: [])
    }

    private struct FloridaResponse: Decodable {
        struct Feature: Decodable {
            struct Attributes: Decodable {
                let FID: Int64
                let SPEED: Double?
                let ROAD_SIDE: String?
            }

            struct Geometry: Decodable {
                let paths: [[[Double]]]
            }

            let attributes: Attributes
            let geometry: Geometry?
        }

        let exceededTransferLimit: Bool?
        let features: [Feature]
    }

    static func parse(_ data: Data) throws -> PostedRoadData {
        let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
        guard response.remark == nil else { throw NavigationSourceError.unavailable }
        let roadways = response.elements.compactMap { element -> Road? in
            guard element.type == "way", let tags = element.tags, tags["area"] != "yes",
                  let coordinates = element.geometry, coordinates.count > 1 else { return nil }
            let points = coordinates.map(\.coordinate)
            return Road(id: element.id, tags: tags, geometry: NavigationLine(points), nodeIDs: element.nodes ?? [], points: points)
        }
        let cameras = response.elements.compactMap { element -> Camera? in
            guard element.type == "node", let tags = element.tags, tags["highway"] == "speed_camera",
                  let lat = element.lat, let lon = element.lon else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
            let heading = tags["direction"].flatMap(Double.init).flatMap { (0...360).contains($0) ? $0 : nil }
                ?? NavigationNetwork.heading(tags["direction"])
            if tags["direction"] != nil && heading == nil { return nil }
            return Camera(nodeID: element.id, coordinate: coordinate, heading: heading)
        }
        let controls = response.elements.compactMap { element -> NavigationRoadControl? in
            guard element.type == "node", let tags = element.tags, let latitude = element.lat, let longitude = element.lon else { return nil }
            return roadControl(id: element.id, tags: tags, coordinate: .init(latitude: latitude, longitude: longitude), roads: roadways)
        }
        return PostedRoadData(roads: roadways, cameras: cameras, controls: controls)
    }

    private struct OverpassResponse: Decodable {
        struct Element: Decodable {
            let type: String
            let id: Int64
            let lat: Double?
            let lon: Double?
            let tags: [String: String]?
            let geometry: [Point]?
            let nodes: [Int64]?
        }
        struct Point: Decodable {
            let lat: Double
            let lon: Double
            var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
        }
        let elements: [Element]
        let remark: String?
    }
}
