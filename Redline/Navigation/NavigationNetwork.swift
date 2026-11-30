import CoreGraphics
import CoreLocation
import Foundation

enum NavigationNetwork {
    static func response(_ request: URLRequest, session: URLSession, maxBytes: Int) async throws -> Data {
        let (body, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode),
              body.count <= maxBytes else { throw NavigationSourceError.unavailable }
        return body
    }

    struct DateParser {
        private let standard = ISO8601DateFormatter()
        private let fractional = ISO8601DateFormatter()

        init() { fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }

        func parse(_ raw: String?) -> Date? {
            guard let raw else { return nil }
            return fractional.date(from: raw) ?? standard.date(from: raw)
        }
    }

    static func text(_ raw: String, limit: Int = 240) -> String {
        String(raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
    }

    static func heading(_ direction: String?) -> Double? {
        switch direction?.lowercased() {
        case "n", "north", "northbound": 0
        case "ne", "northeast", "northeastbound": 45
        case "e", "east", "eastbound": 90
        case "se", "southeast", "southeastbound": 135
        case "s", "south", "southbound": 180
        case "sw", "southwest", "southwestbound": 225
        case "w", "west", "westbound": 270
        case "nw", "northwest", "northwestbound": 315
        default: nil
        }
    }
}

struct OperationalAlert {
    let key: String
    let id = UUID()
    let kind: NavigationAlert.Kind
    let title: String
    let detail: String
    let source: String
    let ends: Date
    var geometry: [CLLocationCoordinate2D] = []
    var heading: Double? = nil
    var voiceAllowed = true

    func item(at coordinate: CLLocationCoordinate2D? = nil) -> NavigationAlert {
        NavigationAlert(id: id, kind: kind, title: title, detail: detail, coordinate: coordinate, source: source)
    }
}

enum WeatherAdvisorySource {
    static func mayCover(_ coordinate: CLLocationCoordinate2D) -> Bool {
        let lat = coordinate.latitude
        let lon = coordinate.longitude
        return ((23...50).contains(lat) && (-126 ... -65).contains(lon)) ||
            ((49...72).contains(lat) && (-180 ... -128).contains(lon)) ||
            ((18...23).contains(lat) && (-161 ... -154).contains(lon)) ||
            ((17...19).contains(lat) && (-68 ... -64).contains(lon)) ||
            ((12...22).contains(lat) && (143...147).contains(lon)) ||
            ((-15 ... -10).contains(lat) && (-173 ... -168).contains(lon))
    }

    static func fetch(near coordinate: CLLocationCoordinate2D, session: URLSession) async throws -> [OperationalAlert] {
        var url = URLComponents(string: "https://api.weather.gov/alerts/active")!
        let point = String(format: "%.3f,%.3f", locale: Locale(identifier: "en_US_POSIX"), coordinate.latitude, coordinate.longitude)
        url.queryItems = [URLQueryItem(name: "point", value: point)]
        var request = URLRequest(url: url.url!, timeoutInterval: 14)
        request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let body = try await NavigationNetwork.response(request, session: session, maxBytes: 2_000_000)
        let response = try JSONDecoder().decode(WeatherResponse.self, from: body)
        let now = Date()
        let dates = NavigationNetwork.DateParser()
        return response.features.compactMap { feature in
            let p = feature.properties
            guard p.status == "Actual", ["Extreme", "Severe"].contains(p.severity),
                  ["Immediate", "Expected"].contains(p.urgency),
                  let expires = dates.parse(p.ends) ?? dates.parse(p.expires), expires > now,
                  dates.parse(p.effective).map({ $0 <= now }) ?? true else { return nil }
            let detail = NavigationNetwork.text(p.headline ?? p.event)
            return OperationalAlert(key: feature.id, kind: .weather, title: NavigationNetwork.text(p.event, limit: 70),
                                    detail: detail, source: "National Weather Service", ends: expires)
        }
    }

    private struct WeatherResponse: Decodable {
        struct Feature: Decodable {
            struct Properties: Decodable {
                let event: String
                let headline: String?
                let status: String
                let severity: String
                let urgency: String
                let effective: String?
                let ends: String?
                let expires: String?
            }
            let id: String
            let properties: Properties
        }
        let features: [Feature]
    }
}

struct WorkZoneFeed {
    let name: String
    let bounds: CGRect
    let url: String

    init(_ name: String, _ latitude: ClosedRange<Double>, _ longitude: ClosedRange<Double>, _ url: String) {
        self.name = name
        bounds = CGRect(x: longitude.lowerBound, y: latitude.lowerBound, width: longitude.upperBound - longitude.lowerBound,
                        height: latitude.upperBound - latitude.lowerBound)
        self.url = url
    }

    static func nearby(_ coordinate: CLLocationCoordinate2D) -> [WorkZoneFeed] {
        let point = CGPoint(x: coordinate.longitude, y: coordinate.latitude)
        return Array(feeds.filter { $0.bounds.contains(point) }.sorted {
            let first = hypot($0.bounds.midX - point.x, $0.bounds.midY - point.y)
            let second = hypot($1.bounds.midX - point.x, $1.bounds.midY - point.y)
            return first < second
        }.prefix(2))
    }

    // No-key WZDx 4 feeds from the US DOT registry. Nearby bounding boxes avoid broadcasting a GPS fix.
    private static let feeds: [Self] = [
        .init("Florida DOT", 24.3...31.1, -87.8 ... -79.9, "https://api.depot.fdot.gov/wzdx-latest"),
        .init("Iowa DOT", 40.3...43.6, -96.7 ... -90, "https://iowa-atms.cloud-q-free.com/api/rest/dataprism/wzdx/wzdxfeed"),
        .init("Minnesota DOT", 43.4...49.4, -97.4 ... -89.4, "https://mn.carsprogram.org/carsapi_v1/api/wzdx"),
        .init("Washington State DOT", 45.5...49.1, -125 ... -116.9, "https://wzdx.wsdot.wa.gov/api/v4/WorkZoneFeed"),
        .init("Idaho DOT", 41.9...49.1, -117.4 ... -110.9, "https://511.idaho.gov/api/wzdx"),
        .init("Indiana DOT", 37.7...41.9, -88.3 ... -84.7, "https://in.carsprogram.org/carsapi_v1/api/wzdx"),
        .init("Missouri DOT", 35.9...40.7, -96 ... -89, "https://traveler.modot.org/timconfig/feed/desktop/mo_wzdx.json"),
        .init("Delaware DOT", 38.4...39.9, -75.9 ... -74.9, "https://wzdx.e-dot.com/del_dot_feed_wzdx_v4.1.geojson"),
        .init("Kentucky Transportation Cabinet", 36.4...39.3, -89.7 ... -81.9, "https://storage.googleapis.com/kytc-its-2020-openrecords/public/feeds/WZDx/kytc_wzdx_v4.1.geojson"),
        .init("Kansas DOT", 36.9...40.1, -102.2 ... -94.5, "https://ks.carsprogram.org/carsapi_v1/api/wzdx"),
        .init("New Jersey DOT", 38.8...41.4, -75.7 ... -73.8, "https://smartworkzones.njit.edu/nj/wzdx"),
        .init("North Dakota DOT", 45.9...49.1, -104.2 ... -96.4, "https://travelfiles.dot.nd.gov/geojson_nc/wzdx_geojson.json"),
        .init("Northern New England DOTs", 42.6...47.6, -73.6 ... -66.8, "https://api.dx.ne-compass.com/wzdx-latest/")
    ]

    func fetch(session: URLSession) async throws -> [OperationalAlert] {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 18)
        request.setValue("application/geo+json, application/json", forHTTPHeaderField: "Accept")
        let bytes = try await NavigationNetwork.response(request, session: session, maxBytes: 8_000_000)
        return try parse(bytes, now: Date())
    }

    func parse(_ bytes: Data, now: Date) throws -> [OperationalAlert] {
        let dates = NavigationNetwork.DateParser()
        guard let response = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let metadata = (response["road_event_feed_info"] ?? response["feed_info"]) as? [String: Any],
              let updated = dates.parse(metadata["update_date"] as? String),
              (-300...7_200).contains(now.timeIntervalSince(updated)),
              let features = response["features"] as? [[String: Any]] else { throw NavigationSourceError.unavailable }
        return features.compactMap { feature in
            guard let id = feature["id"].map({ String(describing: $0) }),
                  let properties = feature["properties"] as? [String: Any], let core = properties["core_details"] as? [String: Any],
                  let eventType = core["event_type"] as? String, ["work-zone", "detour"].contains(eventType),
                  let starts = dates.parse(properties["start_date"] as? String), starts <= now,
                  let ends = dates.parse(properties["end_date"] as? String), ends > now,
                  let geometry = feature["geometry"] as? [String: Any],
                  let type = geometry["type"] as? String, ["LineString", "MultiPoint"].contains(type),
                  let points = geometry["coordinates"] as? [[Double]] else { return nil }
            let status = properties["event_status"] as? String ?? core["event_status"] as? String
            if let status, status != "active" { return nil }
            let coordinates = points.compactMap { point -> CLLocationCoordinate2D? in
                guard point.count >= 2 else { return nil }
                let coordinate = CLLocationCoordinate2D(latitude: point[1], longitude: point[0])
                return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
            }
            guard !coordinates.isEmpty else { return nil }
            let impact = properties["vehicle_impact"] as? String
            let title = impact == "all-lanes-closed" ? "Road closure" : eventType == "detour" ? "Detour" : "Road work"
            let roads = (core["road_names"] as? [String] ?? []).joined(separator: ", ")
            let detail = NavigationNetwork.text((core["description"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? roads)
            // The feed describes one direction. A report without direction is only eligible when its first two points establish it.
            let direction = NavigationNetwork.heading(core["direction"] as? String)
            let inferred = type == "LineString" && coordinates.count >= 2 ? NavigationLine.heading(from: coordinates[0], to: coordinates[1]) : nil
            return OperationalAlert(key: "\(name)/\(id)", kind: .roadwork, title: title, detail: detail, source: name, ends: ends,
                                    geometry: coordinates, heading: direction ?? inferred)
        }
    }
}
