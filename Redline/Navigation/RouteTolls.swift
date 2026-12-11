import CoreLocation
import Foundation
import MapKit

/// What a toll route costs and where it is charged. Apple Maps says only that a route has tolls, so the
/// prices and the toll points come from HERE, asked to drive the same way through points on Apple's line.
struct RouteTolls: Equatable {
    struct Point: Equatable {
        let coordinate: CLLocationCoordinate2D
        let name: String
        /// Cheapest and dearest fare at this point, by payment method (a transponder is often cheaper).
        let low: Double?
        let high: Double?

        /// "$1.25" or "$1.25–2.10"; nil without a price.
        func priceText(_ currency: String) -> String? {
            guard let low else { return nil }
            guard let high, high - low >= 0.05 else { return RouteTolls.money(low, currency) }
            return "\(RouteTolls.money(low, currency))–\(RouteTolls.number(high))"
        }

        static func == (a: Point, b: Point) -> Bool {
            a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
                && a.name == b.name && a.low == b.low && a.high == b.high
        }
    }

    /// Total of the cheapest fares and of the dearest, in `currency`. Nil when HERE knew no price.
    let low: Double?
    let high: Double?
    let currency: String
    let points: [Point]

    /// "$2.10" or "$2.10–3.40"; nil without a price.
    var costText: String? {
        guard let low else { return nil }
        let first = Self.money(low, currency)
        guard let high, high - low >= 0.05 else { return first }
        return "\(first)–\(Self.number(high))"
    }

    static func money(_ value: Double, _ currency: String) -> String {
        currency == "USD" ? "$\(number(value))" : "\(number(value)) \(currency)"
    }

    static func number(_ value: Double) -> String { String(format: "%.2f", value) }
}

enum HERETolls {
    /// Asks HERE for the tolls on the way `route` drives, through five points on its line so HERE takes
    /// the same roads. One routing request. Nil when HERE can't answer.
    static func fetch(for line: NavigationLine, key: String) async -> RouteTolls? {
        guard line.length > 0, let origin = line.coordinate(at: 0), let destination = line.coordinate(at: line.length) else { return nil }
        var parts = URLComponents(string: "https://router.hereapi.com/v8/routes")!
        var items: [URLQueryItem] = [
            .init(name: "transportMode", value: "car"),
            .init(name: "origin", value: "\(origin.latitude),\(origin.longitude)"),
            .init(name: "destination", value: "\(destination.latitude),\(destination.longitude)"),
        ]
        for step in 1...5 {
            if let via = line.coordinate(at: line.length * Double(step) / 6) {
                items.append(.init(name: "via", value: "\(via.latitude),\(via.longitude)!passThrough=true"))
            }
        }
        items += [
            .init(name: "return", value: "summary,tolls"),
            .init(name: "currency", value: "USD"),
            .init(name: "apiKey", value: key),
        ]
        parts.queryItems = items
        guard let url = parts.url, let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parse(object)
    }

    /// Reads the first route of a HERE v8 answer. Each toll's fares are reduced to their cheapest and dearest.
    static func parse(_ object: [String: Any]) -> RouteTolls? {
        guard let routes = object["routes"] as? [[String: Any]], let sections = routes.first?["sections"] as? [[String: Any]] else { return nil }
        var points: [RouteTolls.Point] = []
        var low = 0.0, high = 0.0, priced = false
        var currency = "USD"
        for section in sections {
            for toll in section["tolls"] as? [[String: Any]] ?? [] {
                var prices: [Double] = []
                for fare in toll["fares"] as? [[String: Any]] ?? [] {
                    let price = (fare["convertedPrice"] as? [String: Any]) ?? (fare["price"] as? [String: Any])
                    guard let price else { continue }
                    if let code = price["currency"] as? String { currency = code }
                    if let value = number(price["value"]) { prices.append(value) }
                    if let minimum = number(price["minimum"]) { prices.append(minimum) }
                    if let maximum = number(price["maximum"]) { prices.append(maximum) }
                }
                let tollLow = prices.min(), tollHigh = prices.max()
                if let tollLow, let tollHigh { low += tollLow; high += tollHigh; priced = true }
                let names = (toll["tollSystem"] as? String).map { [$0] } ?? []
                for location in toll["tollCollectionLocations"] as? [[String: Any]] ?? [] {
                    guard let spot = location["location"] as? [String: Any],
                          let lat = number(spot["lat"]), let lng = number(spot["lng"]) else { continue }
                    let name = (location["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? names.first ?? "Toll"
                    points.append(.init(coordinate: .init(latitude: lat, longitude: lng), name: name, low: tollLow, high: tollHigh))
                }
            }
        }
        guard priced || !points.isEmpty else { return nil }
        return RouteTolls(low: priced ? low : nil, high: priced ? high : nil, currency: currency, points: points)
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }
}
