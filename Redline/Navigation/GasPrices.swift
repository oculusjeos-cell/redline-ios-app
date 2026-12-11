import CoreLocation
import Foundation

/// The driver's own Google Maps Platform key, for gas prices along a route (Places API, Search Along Route).
/// Write-only in Settings, like the HERE key.
enum GoogleKey {
    private static let service = "com.redline.telemetry.personal.google"
    private static let account = "api-key"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// A Google API key is 39 characters starting with "AIza".
    static func normalized(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard key.hasPrefix("AIza"), (30...60).contains(key.count), key.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return key
    }

    static func read() -> String? {
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-Redline") }) { return nil }
        return SyncedKeychain.read(query)
    }

    @discardableResult
    static func save(_ key: String?) -> Bool { SyncedKeychain.save(key, query: query) }
}

/// What a fuel grade costs at one station, per US gallon.
struct GasPrice: Equatable, Sendable {
    let name: String
    let coordinate: CLLocationCoordinate2D
    let dollars: Double
    let updated: Date?

    static func == (a: GasPrice, b: GasPrice) -> Bool {
        a.name == b.name && a.dollars == b.dollars && a.coordinate.latitude == b.coordinate.latitude
            && a.coordinate.longitude == b.coordinate.longitude
    }

    var text: String { String(format: "$%.2f", dollars) }
}

/// The grade the driver buys. Defaults from the Garage car's fuel; premium is a choice in Garage.
enum FuelGrade: String, CaseIterable, Identifiable, Codable, Sendable {
    case regular = "Regular", midgrade = "Midgrade", premium = "Premium", diesel = "Diesel"
    var id: Self { self }

    /// Google Places fuel types that count as this grade, best match first.
    var googleTypes: [String] {
        switch self {
        case .regular: ["REGULAR_UNLEADED", "E10"]
        case .midgrade: ["MIDGRADE"]
        case .premium: ["PREMIUM"]
        case .diesel: ["DIESEL"]
        }
    }
}

/// Gas prices for the stations along the road ahead, from Google Places with the driver's key: one Text
/// Search along the route's line per search, well inside Google's free monthly calls.
enum GasPrices {
    /// A station matched to an Apple Maps result this close is the same place.
    static let sameMeters = 150.0

    static func fetch(line: [CLLocationCoordinate2D], origin: CLLocationCoordinate2D, grade: FuelGrade, key: String) async -> [GasPrice] {
        guard line.count >= 2, let url = URL(string: "https://places.googleapis.com/v1/places:searchText") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue("places.displayName,places.location,places.fuelOptions", forHTTPHeaderField: "X-Goog-FieldMask")
        let body: [String: Any] = [
            "textQuery": "gas station",
            "includedType": "gas_station",
            "maxResultCount": 20,
            "searchAlongRouteParameters": ["polyline": ["encodedPolyline": GooglePolyline.encode(simplified(line))]],
            "routingParameters": ["origin": ["latitude": origin.latitude, "longitude": origin.longitude]],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return parse(data, grade: grade)
    }

    static func parse(_ data: Data, grade: FuelGrade) -> [GasPrice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let places = root["places"] as? [[String: Any]] else { return [] }
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainDates = ISO8601DateFormatter()
        return places.compactMap { place in
            guard let location = place["location"] as? [String: Any],
                  let lat = location["latitude"] as? Double, let lon = location["longitude"] as? Double,
                  let fuel = place["fuelOptions"] as? [String: Any],
                  let prices = fuel["fuelPrices"] as? [[String: Any]] else { return nil }
            let name = (place["displayName"] as? [String: Any])?["text"] as? String ?? "Gas station"
            for type in grade.googleTypes {
                guard let entry = prices.first(where: { $0["type"] as? String == type }),
                      let price = entry["price"] as? [String: Any],
                      (price["currencyCode"] as? String ?? "USD") == "USD" else { continue }
                let units = Double(price["units"] as? String ?? "") ?? (price["units"] as? Double) ?? 0
                let nanos = (price["nanos"] as? Double) ?? Double(price["nanos"] as? Int ?? 0)
                let dollars = units + nanos / 1_000_000_000
                guard dollars > 0.5, dollars < 20 else { continue }
                let stamp = entry["updateTime"] as? String
                let updated = stamp.flatMap { dates.date(from: $0) ?? plainDates.date(from: $0) }
                return GasPrice(name: name, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                dollars: dollars, updated: updated)
            }
            return nil
        }
    }

    /// The price for a station Apple found, matched by place.
    static func price(for coordinate: CLLocationCoordinate2D, in prices: [GasPrice]) -> GasPrice? {
        prices.map { ($0, Geo.distance(coordinate.latitude, coordinate.longitude, $0.coordinate.latitude, $0.coordinate.longitude)) }
            .filter { $0.1 <= sameMeters }
            .min { $0.1 < $1.1 }?.0
    }

    /// At most about 200 points, so the request stays small; the search only needs the road's shape.
    static func simplified(_ line: [CLLocationCoordinate2D], limit: Int = 200) -> [CLLocationCoordinate2D] {
        guard line.count > limit else { return line }
        let step = Double(line.count - 1) / Double(limit - 1)
        return (0..<limit).map { line[min(line.count - 1, Int((Double($0) * step).rounded()))] }
    }
}

/// Google's encoded polyline format, five decimal places.
enum GooglePolyline {
    static func encode(_ coordinates: [CLLocationCoordinate2D]) -> String {
        var output = ""
        var lastLat = 0, lastLon = 0
        for coordinate in coordinates {
            let lat = Int((coordinate.latitude * 1e5).rounded())
            let lon = Int((coordinate.longitude * 1e5).rounded())
            output += encode(lat - lastLat) + encode(lon - lastLon)
            lastLat = lat
            lastLon = lon
        }
        return output
    }

    private static func encode(_ value: Int) -> String {
        var v = value < 0 ? ~(value << 1) : value << 1
        var chunk = ""
        while v >= 0x20 {
            chunk.append(Character(UnicodeScalar(UInt8((0x20 | (v & 0x1f)) + 63))))
            v >>= 5
        }
        chunk.append(Character(UnicodeScalar(UInt8(v + 63))))
        return chunk
    }
}
