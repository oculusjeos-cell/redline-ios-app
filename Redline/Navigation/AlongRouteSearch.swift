import CoreLocation
import MapKit
import Observation
import SwiftUI

/// Places of one kind along the road still to drive: gas, food, coffee. Apple is asked around a handful of
/// points spaced along the route ahead, the answers are matched back onto the route, and each place is
/// ranked by the time it adds to the trip. Places behind the car or well off the route are left out.
@MainActor @Observable
final class AlongRouteSearch {
    struct Result: Identifiable {
        /// The same place keeps its id as more of the route answers, so its pin stays put.
        let id: UUID
        let place: NavigationPlace
        let look: NearbyLook
        /// Metres along the route from the car to where the place sits beside it.
        let ahead: Double
        /// Metres along the whole route to that point.
        let along: Double
        /// Metres from the route line to the place.
        let offRoute: Double
        /// Seconds the stop adds to the drive, there and back to the route. Not time spent at the place.
        var added: TimeInterval
        /// Apple timed the detour; otherwise `added` is an estimate from the distance off the route.
        var timed = false
        /// For gas stations with the driver's Google key: the price of their grade here.
        var price: GasPrice?

        var addedText: String {
            let minutes = max(1, Int((added / 60).rounded()))
            return minutes < 60 ? "Adds \(minutes) min" : "Adds \(minutes / 60) h \(minutes % 60) min"
        }

        var pin: NearbyPin {
            NearbyPin(id: id, coordinate: place.mapItem.placemark.coordinate, title: place.title,
                      symbol: look.symbol, tint: UIColor(look.tint), subtitle: addedText)
        }
    }

    /// The kinds offered as one tap searches, in the order a driver most often wants them.
    static let kinds: [NearbyKind] = ["Gas Stations", "Restaurants", "Coffee", "EV Chargers", "Groceries",
                                      "Parking", "Restrooms", "ATMs"].compactMap { title in
        NearbyKind.all.first { $0.title == title }
    }

    private(set) var kind: NearbyKind?
    private(set) var results: [Result] = []
    /// Gas stations by price instead of time added.
    var cheapestFirst = false
    /// The grade the driver buys, from the Garage. Set by the app.
    static var fuelGrade: () -> FuelGrade = { .regular }

    /// Whether any result has a price, so the list can offer to sort by it.
    var hasPrices: Bool { results.contains { $0.price != nil } }
    /// The lowest price among the results.
    var cheapest: Double? { results.compactMap { $0.price?.dollars }.min() }

    /// Results in the order the list shows them.
    var ordered: [Result] {
        guard cheapestFirst, hasPrices else { return results }
        return results.sorted { ($0.price?.dollars ?? .infinity, $0.added) < ($1.price?.dollars ?? .infinity, $1.added) }
    }
    private(set) var isSearching = false
    private(set) var failed = false
    /// A result picked on the map, shown first in the list.
    var focused: UUID?

    @ObservationIgnored private var task: Task<Void, Never>?

    var pins: [NearbyPin] { results.map(\.pin) }

    func clear() {
        cheapestFirst = false
        task?.cancel()
        task = nil
        kind = nil
        results = []
        isSearching = false
        failed = false
        focused = nil
    }

    /// Looks for `kind` on the route ahead of `progress` metres.
    func search(_ kind: NearbyKind, on route: DrivingRoute, from progress: Double, fixture: Bool = false) {
        task?.cancel()
        self.kind = kind
        results = []
        failed = false
        focused = nil
        isSearching = true
        let line = route.geometry
        let speed = route.expectedTravelTime > 0 ? route.distance / route.expectedTravelTime : 15
        if fixture {
            results = Self.fixtureResults(kind, line: line, progress: progress)
            isSearching = false
            return
        }
        let samples = Self.samples(along: line, from: progress)
        // Prices come from Google in one ask along the road ahead, while Apple finds the stations.
        let grade = Self.fuelGrade()
        let pricing: Task<[GasPrice], Never>? = kind.title == "Gas Stations" ? GoogleKey.read().map { key in
            let ahead = line.coordinates(from: progress, to: min(line.length, progress + 160_000))
            let origin = line.coordinate(at: progress)
            return Task { () -> [GasPrice] in
                guard let origin else { return [] }
                return await GasPrices.fetch(line: ahead, origin: origin, grade: grade, key: key)
            }
        } : nil
        task = Task { [weak self] in
            defer { pricing?.cancel() }
            var items: [MKMapItem] = []
            var ranked: [Result] = []
            // Nearest stretch first, and the list fills in as each stretch answers.
            for sample in samples {
                let found = await Self.find(kind, around: sample.coordinate, radius: sample.radius)
                guard !Task.isCancelled, let self else { return }
                items += found
                ranked = Self.rank(items, kind: kind, line: line, progress: progress, routeSpeed: speed)
                self.results = ranked
            }
            if ranked.isEmpty, let wide = Self.wideRegion(line: line, from: progress) {
                // Nothing in the circles: one ask over the whole drive ahead, so a quiet answer from Apple
                // for one stretch does not read as nothing on the route.
                items += await Self.find(kind, in: wide)
                guard !Task.isCancelled, let self else { return }
                ranked = Self.rank(items, kind: kind, line: line, progress: progress, routeSpeed: speed)
                self.results = ranked
            }
            guard !Task.isCancelled, let self else { return }
            self.isSearching = false
            self.failed = ranked.isEmpty
            // Apple times the detour for the closest few; the rest keep their estimate.
            for index in ranked.indices.prefix(6) {
                guard !Task.isCancelled else { return }
                if let seconds = await Self.timedDetour(ranked[index], line: line, routeSpeed: speed) {
                    ranked[index].added = seconds
                    ranked[index].timed = true
                }
            }
            guard !Task.isCancelled else { return }
            if let pricing {
                let prices = await pricing.value
                guard !Task.isCancelled else { return }
                for index in ranked.indices {
                    ranked[index].price = GasPrices.price(for: ranked[index].place.mapItem.placemark.coordinate, in: prices)
                }
                // The middle price nearby becomes the price trip fuel costs use, unless the driver set one.
                if let typical = FuelCost.typical(prices.map(\.dollars)) { FuelCost.setPrice(typical, byDriver: false) }
            }
            self.results = Self.sorted(ranked)
        }
    }

    // MARK: Ranking

    struct Sample { let coordinate: CLLocationCoordinate2D; let radius: Double }

    /// Up to seven circles that cover the route ahead, nearest first, out to 160 km.
    static func samples(along line: NavigationLine, from progress: Double) -> [Sample] {
        let remaining = max(0, line.length - progress)
        guard remaining > 0 else { return [] }
        let horizon = min(remaining, 160_000)
        let count = max(1, min(7, Int((horizon / 6_000).rounded(.up))))
        let spacing = horizon / Double(count)
        let radius = min(12_000, max(1_500, spacing * 0.65))
        return (0..<count).compactMap { index in
            let meters = progress + spacing * (Double(index) + 0.5)
            return line.coordinate(at: min(line.length, meters)).map { Sample(coordinate: $0, radius: radius) }
        }
    }

    /// Matches places onto the route, drops those behind the car or far off it, removes repeats and sorts by
    /// time added, then by how soon they come.
    static func rank(_ items: [MKMapItem], kind: NearbyKind, line: NavigationLine, progress: Double,
                     routeSpeed: Double) -> [Result] {
        var kept: [Result] = []
        for item in items {
            let point = item.placemark.coordinate
            guard CLLocationCoordinate2DIsValid(point),
                  let match = line.match(point, meters: max(0, progress - 50)...line.length) else { continue }
            let off = match.offsetFromLine
            let ahead = match.distanceAlong - progress
            // Further along, a longer way off is still worth it; near the car it must be close to the road.
            let allowed = min(4_000, 1_200 + ahead * 0.03)
            guard ahead >= -50, off <= allowed else { continue }
            let duplicate = kept.contains { other in
                other.place.title == NavigationPlace(item).title
                    && NavigationLine.distance(other.place.mapItem.placemark.coordinate, point) < 80
            }
            guard !duplicate else { continue }
            let look = item.pointOfInterestCategory.map { NearbyLook.look(for: $0) }.flatMap { $0 == .place ? nil : $0 } ?? kind.look
            let place = NavigationPlace(item)
            kept.append(Result(id: stableID(place.title, point), place: place, look: look, ahead: max(0, ahead),
                               along: match.distanceAlong, offRoute: off,
                               added: estimate(offRoute: off)))
        }
        return Array(sorted(kept).prefix(25))
    }

    /// An id from the name and position, the same on every answer.
    static func stableID(_ title: String, _ point: CLLocationCoordinate2D) -> UUID {
        let key = "\(title)|\((point.latitude * 10_000).rounded())|\((point.longitude * 10_000).rounded())"
        var a: UInt64 = 0xcbf2_9ce4_8422_2325, b: UInt64 = 0x8422_2325_cbf2_9ce4
        for byte in key.utf8 {
            a = (a ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            b = (b &* 0x0000_0100_0000_01b3) ^ UInt64(byte)
        }
        let bytes = withUnsafeBytes(of: (a.bigEndian, b.bigEndian)) { Array($0) }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// There and back from the route at side road speed, plus a little for turning in and out.
    static func estimate(offRoute: Double) -> TimeInterval {
        30 + (2 * offRoute * 1.3) / 11
    }

    static func sorted(_ results: [Result]) -> [Result] {
        results.sorted { lhs, rhs in
            let a = Int((lhs.added / 60).rounded()), b = Int((rhs.added / 60).rounded())
            return a != b ? a < b : lhs.ahead < rhs.ahead
        }
    }

    // MARK: Apple

    private static func find(_ kind: NearbyKind, around center: CLLocationCoordinate2D,
                                         radius: Double) async -> [MKMapItem] {
        // By category first: Apple's points of interest of that kind in the circle, with no words to
        // interpret. It is what Apple Maps' own along-route search returns.
        if let category = kind.category {
            let request = MKLocalPointsOfInterestRequest(center: center, radius: min(radius, MKLocalPointsOfInterestRequest.maxRadius))
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [category])
            let items = await run(MKLocalSearch(request: request))
            if !items.isEmpty { return items }
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = kind.single
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        return await run(MKLocalSearch(request: request))
    }

    /// The region around the route ahead, a little larger than its line, out to the samples' horizon.
    static func wideRegion(line: NavigationLine, from progress: Double) -> MKCoordinateRegion? {
        let points = line.coordinates(from: progress, to: min(line.length, progress + 160_000))
        guard points.count > 1 else { return nil }
        let lats = points.map(\.latitude), lons = points.map(\.longitude)
        guard let south = lats.min(), let north = lats.max(), let west = lons.min(), let east = lons.max() else { return nil }
        return MKCoordinateRegion(center: .init(latitude: (south + north) / 2, longitude: (west + east) / 2),
                                  span: .init(latitudeDelta: max(0.02, (north - south) * 1.1),
                                              longitudeDelta: max(0.02, (east - west) * 1.1)))
    }

    private static func find(_ kind: NearbyKind, in region: MKCoordinateRegion) async -> [MKMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = kind.single
        request.resultTypes = .pointOfInterest
        if let category = kind.category { request.pointOfInterestFilter = MKPointOfInterestFilter(including: [category]) }
        request.region = region
        return await run(MKLocalSearch(request: request))
    }

    /// One search, asked again once after a short wait when Apple says too many were asked at once.
    private static func run(_ search: @autoclosure () -> MKLocalSearch) async -> [MKMapItem] {
        for attempt in 0..<2 {
            do {
                return try await search().start().mapItems
            } catch {
                guard attempt == 0, (error as? MKError)?.code == .loadingThrottled, !Task.isCancelled else { return [] }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
        return []
    }

    /// Seconds the detour adds: from a point on the route before the place, to it, and back onto the route
    /// after it, less the time the route itself takes between those two points.
    private static func timedDetour(_ result: Result, line: NavigationLine, routeSpeed: Double) async -> TimeInterval? {
        let before = max(0, result.along - 1_500), after = result.along + 1_500
        guard let from = line.coordinate(at: before),
              let to = line.coordinate(at: min(line.length, after)) else { return nil }
        let place = result.place.mapItem
        async let there = eta(from: MKMapItem(placemark: MKPlacemark(coordinate: from)), to: place)
        async let back = eta(from: place, to: MKMapItem(placemark: MKPlacemark(coordinate: to)))
        guard let a = await there, let b = await back else { return nil }
        let direct = (min(line.length, after) - before) / max(5, routeSpeed)
        return max(30, a + b - direct)
    }

    private static func eta(from: MKMapItem, to: MKMapItem) async -> TimeInterval? {
        let request = MKDirections.Request()
        request.source = from
        request.destination = to
        request.transportType = .automobile
        return try? await MKDirections(request: request).calculateETA().expectedTravelTime
    }

    // MARK: Tests

    /// Without the network: the stop place and a fuel station beside the fixture route.
    private static func fixtureResults(_ kind: NearbyKind, line: NavigationLine, progress: Double) -> [Result] {
        let coffee = NavigationFixture.stop
        let fuelItem = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.8850, longitude: -87.6209),
                                                        addressDictionary: ["City": "Chicago", "State": "IL"]))
        fuelItem.name = "Test Fuel"
        return rank([fuelItem, coffee.mapItem], kind: kind, line: line, progress: progress, routeSpeed: 10)
    }
}
