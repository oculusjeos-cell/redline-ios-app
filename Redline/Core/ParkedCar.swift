import Foundation
import Observation

/// A car audio route change. Saved inside the parked-car record, so its keys stay as they are.
struct VehicleTransition: Codable, Equatable, Sendable {
    let id: UUID
    let connected: Bool
    let observedAt: Date

    /// The car has to stay gone this long before Redline calls it parked.
    var deadline: Date { observedAt.addingTimeInterval(60) }
}

struct ParkedCarLocation: Codable, Identifiable, Sendable {
    let id: UUID
    let latitude: Double
    let longitude: Double
    let parkedAt: Date
    let fixAt: Date
    let accuracyMeters: Double
}

enum ParkedCarPolicy {
    static let homeRadius = 50.0
    /// Only measured fixes current at disconnect qualify. Include possible motion since that fix
    /// in the displayed uncertainty; a weak/stale fix supplies no parked coordinate.
    static func location(for transition: VehicleTransition, point: TripPoint?) -> ParkedCarLocation? {
        guard let point, !transition.connected,
              Geo.valid(latitude: point.latitude, longitude: point.longitude),
              point.horizontalAccuracy.isFinite, (0...25).contains(point.horizontalAccuracy),
              point.speedMPS.isFinite, (0...3).contains(point.speedMPS) else { return nil }
        let age = transition.observedAt.timeIntervalSince(point.timestamp)
        guard age.isFinite, (0...15).contains(age) else { return nil }
        let uncertainty = point.horizontalAccuracy + point.speedMPS * age
        guard uncertainty <= 40 else { return nil }
        return ParkedCarLocation(id: transition.id, latitude: point.latitude, longitude: point.longitude,
            parkedAt: transition.observedAt, fixAt: point.timestamp, accuracyMeters: uncertainty)
    }
    static func confidentlyHome(_ location: ParkedCarLocation, home: SavedPlace?) -> Bool {
        guard let home, home.kind == .home, home.isValid else { return false }
        return Geo.distance(location.latitude, location.longitude, home.latitude, home.longitude) + location.accuracyMeters + (home.referenceAccuracyMeters ?? 0) <= homeRadius
    }
}

@MainActor @Observable
final class ParkedCarStore {
    struct Candidate: Codable {
        let transition: VehicleTransition
        let location: ParkedCarLocation?
    }
    private struct Value: Codable {
        var pin: ParkedCarLocation?
        var pending: Candidate?
        var lastEpisode: UUID?
    }
    static let key = "navigation.parkedCar.v1"
    private(set) var pin: ParkedCarLocation?
    private(set) var pending: Candidate?
    private(set) var status: String?
    private(set) var rejectedRecords = 0
    private var lastEpisode: UUID?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.key) else { return }
        guard let value = try? JSONDecoder().decode(Value.self, from: data) else {
            rejectedRecords = 1
            status = "The saved parking record could not be read."
            return
        }
        if let pin = value.pin {
            if Self.valid(pin) { self.pin = pin } else { rejectedRecords += 1 }
        }
        if let pending = value.pending {
            if !pending.transition.connected, pending.transition.observedAt.timeIntervalSinceReferenceDate.isFinite,
               pending.location.map({ Self.valid($0) && $0.id == pending.transition.id && $0.parkedAt == pending.transition.observedAt }) ?? true { self.pending = pending }
            else { rejectedRecords += 1 }
        }
        if rejectedRecords > 0 { status = "\(rejectedRecords) invalid parking records could not be loaded." }
        lastEpisode = value.lastEpisode
    }
    func capture(_ transition: VehicleTransition, point: TripPoint?) {
        guard !transition.connected, pending?.transition.id != transition.id, lastEpisode != transition.id else { return }
        pin = nil
        pending = Candidate(transition: transition, location: ParkedCarPolicy.location(for: transition, point: point))
        status = nil
        persist()
    }
    func cancel(reconnected: Bool) {
        guard pending != nil || (reconnected && pin != nil) || status != nil else { return }
        pending = nil
        if reconnected { pin = nil }
        status = nil
        persist()
    }
    func confirm(_ transition: VehicleTransition, at date: Date, home: SavedPlace?) {
        guard let candidate = pending, candidate.transition.id == transition.id,
              date >= transition.deadline else { return }
        pending = nil; pin = nil; lastEpisode = transition.id
        // Do not claim a current parking episode from an hours-old suspended observer.
        if date.timeIntervalSince(transition.observedAt) > 180 {
            status = "Parking could not be confirmed while Redline was inactive."
        } else if let location = candidate.location {
            if !ParkedCarPolicy.confidentlyHome(location, home: home) { pin = location }
            status = nil
        } else {
            status = "No recent, accurate location was available at the car disconnect."
        }
        persist()
    }
    func dismiss() { pin = nil; persist() }
    private func persist() {
        if let data = try? JSONEncoder().encode(Value(pin: pin, pending: pending, lastEpisode: lastEpisode)) { defaults.set(data, forKey: Self.key) }
    }
    private static func valid(_ pin: ParkedCarLocation) -> Bool {
        Geo.valid(latitude: pin.latitude, longitude: pin.longitude) && pin.accuracyMeters.isFinite &&
            (0...40).contains(pin.accuracyMeters) && pin.parkedAt.timeIntervalSinceReferenceDate.isFinite &&
            pin.fixAt.timeIntervalSinceReferenceDate.isFinite && (0...15).contains(pin.parkedAt.timeIntervalSince(pin.fixAt))
    }
}
