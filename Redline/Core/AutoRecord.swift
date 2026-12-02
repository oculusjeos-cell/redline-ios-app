import Foundation

/// The route being followed, as recording needs it: where it ends and what that place is called.
struct GuidedRoute: Equatable, Sendable {
    let name: String?
    let latitude: Double
    let longitude: Double

    /// Placeholder titles name no place, so they never label a trip.
    init(name: String?, latitude: Double, longitude: Double) {
        let value = AtlasVisits.cleanName(name)
        let placeholder = ["Destination", "Dropped pin", "Parked car"].contains { value?.localizedCaseInsensitiveCompare($0) == .orderedSame }
        self.name = placeholder ? nil : value
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Recording rules, apart from Core Location so tests can drive them. Recording is always on and silent:
/// a trip starts when driving is detected or a route starts, and ends when the car parks or disconnects,
/// the driver walks away, the fixes stop, or the route arrives.
enum AutoRecord {
    /// A finished trip shorter than this was a false start: GPS drift, a car moved in a driveway, a route started and dropped.
    static let shortestTrip = 150.0
    static let parkedAfter: TimeInterval = 175
    static let walkingAfter: TimeInterval = 30
    /// The car's audio route has been gone this long without the phone moving at driving speed: the drive ended there.
    static let carGoneAfter: TimeInterval = 30
    static let staleAfter: TimeInterval = 420
    /// An arrival this close to the destination names the trip after it.
    static let arrivalRadius = 300.0

    static func keeps(_ trip: TripAccumulator) -> Bool { trip.summary.distanceMeters >= shortestTrip }

    /// Where a trip ends on its own: the car disconnected, else parked long enough, else walked away from.
    /// Never while a route is followed, since a long light or a queue is not the end of the drive.
    static func cutoff(for trip: TripAccumulator, at point: TripPoint, walkingSince: Date?, carLeftAt: Date? = nil, routing: Bool) -> Date? {
        cutoff(for: trip, asOf: point.timestamp, walkingSince: walkingSince, carLeftAt: carLeftAt, routing: routing)
    }

    /// The same check on the clock alone. A parked phone's fixes are filtered out as jitter, so a check that
    /// waited for the next fix could hold a finished trip off the list for minutes.
    static func cutoff(for trip: TripAccumulator, asOf time: Date, walkingSince: Date?, carLeftAt: Date? = nil, routing: Bool) -> Date? {
        guard !routing else { return nil }
        if let carLeftAt, time.timeIntervalSince(carLeftAt) >= carGoneAfter { return carLeftAt }
        let parked = trip.stationarySince.flatMap { time.timeIntervalSince($0.timestamp) >= parkedAfter ? $0.timestamp : nil }
        let walked = walkingSince.flatMap { time.timeIntervalSince($0) >= walkingAfter ? $0 : nil }
        return parked ?? walked
    }

    /// A trip whose fixes stopped coming ended where the last one was.
    static func isStale(_ trip: TripAccumulator, at now: Date, routing: Bool) -> Bool {
        guard !routing else { return false }
        return now.timeIntervalSince(trip.last?.timestamp ?? trip.summary.startedAt) >= staleAfter
    }

    /// The destination's name, when the trip ended near it.
    static func destinationName(of route: GuidedRoute?, for trip: TripAccumulator) -> String? {
        guard let route, let name = route.name, let last = trip.last else { return nil }
        return Geo.distance(last.latitude, last.longitude, route.latitude, route.longitude) <= arrivalRadius ? name : nil
    }
}
