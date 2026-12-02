import Foundation
import XCTest
@testable import Redline

final class AutoRecordTests: XCTestCase {
    private let epoch = Date(timeIntervalSinceReferenceDate: 300_000)

    /// The exact drive NavigationTests sends to the simulator: eight fixes, 3 s and about 56 m apart, no Motion data.
    /// The third fix starts the trip, and the whole drive clears the false-start rule with room to spare.
    /// The simulator may also repeat each fix every second until the next one; that drive is kept too.
    func testTheSimulatedUITestDriveStartsATripThatIsKept() throws {
        for repeats in [false, true] {
            var filter = TelemetryFilter()
            var detector = DriveStartDetector()
            var trip: TripAccumulator?
            var startedAt: Int?
            for step in 0..<8 {
                for echo in 0..<(repeats ? 3 : 1) {
                    let fix = GPSFix(timestamp: epoch.addingTimeInterval(Double(step * 3 + echo)), latitude: 41.88188 + Double(step) * 0.0005,
                                     longitude: -87.62793, altitude: 184, horizontalAccuracy: 6, verticalAccuracy: 4,
                                     speed: 15, speedAccuracy: 1, heading: 0)
                    let point = try XCTUnwrap(filter.ingest(fix), "repeats: \(repeats), step \(step)")
                    if var active = trip {
                        active.append(point)
                        trip = active
                    } else if let confirmed = detector.consider(point, automotive: false, pedestrian: false) {
                        var active = TripAccumulator(startedAt: confirmed[0].timestamp)
                        for point in confirmed { active.append(point) }
                        trip = active
                        startedAt = step
                    }
                }
                if step == 2 { XCTAssertFalse(AutoRecord.keeps(try XCTUnwrap(trip)), "Three fixes alone are a false start") }
            }
            XCTAssertEqual(startedAt, 2)
            let kept = try XCTUnwrap(trip)
            XCTAssertGreaterThan(kept.summary.distanceMeters, 2 * AutoRecord.shortestTrip)
            XCTAssertTrue(AutoRecord.keeps(kept))
        }
    }

    func testParkingEndsATripOnlyOnceTheRouteIsOver() throws {
        var trip = TripAccumulator(startedAt: epoch)
        var last: TripPoint?
        for second in stride(from: 0, through: 300, by: 10) {
            let moving = second <= 60
            let point = point(at: Double(second), north: moving ? Double(second) * 12 : 720, speed: moving ? 12 : 0)
            trip.append(point)
            last = point
        }
        let now = try XCTUnwrap(last)
        let parkedAt = epoch.addingTimeInterval(70)
        XCTAssertNil(AutoRecord.cutoff(for: trip, at: now, walkingSince: nil, routing: true))
        XCTAssertEqual(AutoRecord.cutoff(for: trip, at: now, walkingSince: nil, routing: false), parkedAt)
        // Walking away ends it sooner than parking would.
        let early = point(at: 120, north: 720, speed: 0)
        XCTAssertNil(AutoRecord.cutoff(for: trip, at: early, walkingSince: epoch.addingTimeInterval(95), routing: false))
        XCTAssertEqual(AutoRecord.cutoff(for: trip, at: early, walkingSince: epoch.addingTimeInterval(90), routing: false),
                       epoch.addingTimeInterval(90))
        // Fixes that stop coming end it too, but never mid-route.
        let silent = now.timestamp.addingTimeInterval(AutoRecord.staleAfter)
        XCTAssertTrue(AutoRecord.isStale(trip, at: silent, routing: false))
        XCTAssertFalse(AutoRecord.isStale(trip, at: silent, routing: true))
        XCTAssertTrue(AutoRecord.isStale(TripAccumulator(startedAt: epoch), at: epoch.addingTimeInterval(AutoRecord.staleAfter), routing: false))
        // The car disconnecting ends it at the disconnect once the phone has not driven off again.
        let leftAt = epoch.addingTimeInterval(65)
        let soon = point(at: 90, north: 720, speed: 0)
        XCTAssertNil(AutoRecord.cutoff(for: trip, at: soon, walkingSince: nil, carLeftAt: leftAt, routing: false))
        let later = point(at: 95, north: 720, speed: 0)
        XCTAssertEqual(AutoRecord.cutoff(for: trip, at: later, walkingSince: nil, carLeftAt: leftAt, routing: false), leftAt)
        XCTAssertNil(AutoRecord.cutoff(for: trip, at: later, walkingSince: nil, carLeftAt: leftAt, routing: true))
        // The clock alone ends a parked trip, with no new fix needed.
        var parked = TripAccumulator(startedAt: epoch)
        for second in stride(from: 0, through: 80, by: 10) {
            let moving = second <= 60
            parked.append(point(at: Double(second), north: moving ? Double(second) * 12 : 720, speed: moving ? 12 : 0))
        }
        XCTAssertNil(AutoRecord.cutoff(for: parked, asOf: epoch.addingTimeInterval(200), walkingSince: nil, routing: false))
        XCTAssertEqual(AutoRecord.cutoff(for: parked, asOf: epoch.addingTimeInterval(70 + AutoRecord.parkedAfter), walkingSince: nil,
                                         routing: false), parkedAt)
    }

    func testAnArrivalNamesTheTripOnlyNearARealDestination() {
        var trip = TripAccumulator(startedAt: epoch)
        trip.append(point(at: 0, north: 0, speed: 10))
        let near = GuidedRoute(name: "  Navy Pier ", latitude: 41.88188 + 200 / 111_195, longitude: -87.62793)
        XCTAssertEqual(AutoRecord.destinationName(of: near, for: trip), "Navy Pier")
        let far = GuidedRoute(name: "Navy Pier", latitude: 41.88188 + 400 / 111_195, longitude: -87.62793)
        XCTAssertNil(AutoRecord.destinationName(of: far, for: trip))
        XCTAssertNil(GuidedRoute(name: "Dropped pin", latitude: 0, longitude: 0).name)
        XCTAssertNil(GuidedRoute(name: "destination", latitude: 0, longitude: 0).name)
        trip.nameDestination(AutoRecord.destinationName(of: near, for: trip))
        XCTAssertEqual(trip.summary.endPlaceName, "Navy Pier")
        trip.nameDestination("Somewhere else")
        XCTAssertEqual(trip.summary.endPlaceName, "Navy Pier", "A name already found for the endpoint stays")
    }

    private func point(at seconds: Double, north meters: Double, speed: Double) -> TripPoint {
        TripPoint(timestamp: epoch.addingTimeInterval(seconds), latitude: 41.88188 + meters / 111_195, longitude: -87.62793,
                  speedMPS: speed, altitude: 184, horizontalAccuracy: 5, heading: 0, verticalAccuracy: 4,
                  accelerationMPS2: nil, isSegmentStart: seconds == 0)
    }
}
