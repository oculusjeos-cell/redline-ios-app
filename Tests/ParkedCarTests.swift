import XCTest
@testable import Redline

final class ParkedCarTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    func testDisconnectFixIsFrozenPersistedAndConfirmedOnlyAfterSixtySeconds() throws {
        let suite = "RedlineParkingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ParkedCarStore(defaults: defaults)
        let stop = transition()
        store.capture(stop, point: point())
        store.capture(stop, point: point(latitude: 0.01)) // Phone walking must not replace the disconnect fix.
        XCTAssertNil(store.pin)
        let restored = ParkedCarStore(defaults: defaults)
        XCTAssertEqual(restored.pending?.location?.latitude, 0)
        restored.confirm(stop, at: origin.addingTimeInterval(59), home: nil)
        XCTAssertNil(restored.pin)
        restored.confirm(stop, at: origin.addingTimeInterval(60), home: nil)
        XCTAssertEqual(restored.pin?.latitude, 0)
        XCTAssertEqual(restored.pin?.fixAt, origin)
        XCTAssertEqual(restored.pin?.accuracyMeters, 5)
        restored.capture(stop, point: point(latitude: 0.02))
        XCTAssertNil(restored.pending, "A confirmed episode was captured twice")
        XCTAssertEqual(ParkedCarStore(defaults: defaults).pin?.id, stop.id)
        restored.dismiss()
        XCTAssertNil(ParkedCarStore(defaults: defaults).pin)
    }

    func testStaleWeakFutureAndMovingFixesCannotInventAParkingPosition() {
        let stop = transition()
        XCTAssertNil(ParkedCarPolicy.location(for: stop, point: nil))
        XCTAssertNil(ParkedCarPolicy.location(for: stop, point: point(age: 16)))
        XCTAssertNil(ParkedCarPolicy.location(for: stop, point: point(age: -1)))
        XCTAssertNil(ParkedCarPolicy.location(for: stop, point: point(accuracy: 50)))
        XCTAssertNil(ParkedCarPolicy.location(for: stop, point: point(speed: 5)))
        XCTAssertEqual(ParkedCarPolicy.location(for: stop, point: point(age: 10, speed: 2))?.accuracyMeters, 25)
    }

    func testHomeSkipNeedsTheWholeUncertaintyInsideTheSavedHomeRadius() throws {
        let location = try XCTUnwrap(ParkedCarPolicy.location(for: transition(), point: point()))
        let home = SavedPlace(kind: .home, name: "Home", address: "", latitude: 0, longitude: 0)
        XCTAssertTrue(ParkedCarPolicy.confidentlyHome(location, home: home))
        let edge = SavedPlace(kind: .home, name: "Home", address: "", latitude: 48 / 111_195, longitude: 0)
        XCTAssertFalse(ParkedCarPolicy.confidentlyHome(location, home: edge))
        XCTAssertFalse(ParkedCarPolicy.confidentlyHome(location, home: nil))
        let favorite = SavedPlace(name: "Home", address: "", latitude: 0, longitude: 0)
        XCTAssertFalse(ParkedCarPolicy.confidentlyHome(location, home: favorite))
        var uncertainHome = home
        uncertainHome.referenceAccuracyMeters = 50
        XCTAssertFalse(ParkedCarPolicy.confidentlyHome(location, home: uncertainHome))
    }

    @MainActor
    func testReconnectCancelsCandidateAndExpiredConfirmationPublishesNothing() throws {
        let suite = "RedlineParkingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ParkedCarStore(defaults: defaults)
        let stop = transition()
        store.capture(stop, point: point())
        store.cancel(reconnected: true)
        store.confirm(stop, at: origin.addingTimeInterval(60), home: nil)
        XCTAssertNil(store.pin)
        let next = transition()
        store.capture(next, point: point())
        store.confirm(next, at: origin.addingTimeInterval(181), home: nil)
        XCTAssertNil(store.pin)
        XCTAssertNotNil(store.status)
        let atHome = transition()
        store.capture(atHome, point: point())
        store.confirm(atHome, at: origin.addingTimeInterval(60), home: SavedPlace(kind: .home, name: "Home", address: "", latitude: 0, longitude: 0))
        XCTAssertNil(store.pin)
    }

    @MainActor
    func testRealMatchedRouteLossIsIndependentOfFocusAndTripTimingAndDeduplicated() throws {
        let vehicle = VehicleAutomation(defaults: .standard, fixture: true)
        vehicle.setMode(.bluetoothAndFocus)
        vehicle.setName("Test car")
        vehicle.parkingRouteIsGone = { true }
        var captured: [VehicleTransition] = [], parked: [VehicleTransition] = [], trips: [VehicleTransition] = []
        vehicle.onParkingObserved = { captured.append($0) }
        vehicle.onParkingConfirmed = { parked.append($0) }
        vehicle.onConfirmed = { trips.append($0) }
        let tripStop = try XCTUnwrap(vehicle.record(.drivingFocusOff, name: "Test car", at: origin))
        XCTAssertTrue(captured.isEmpty, "Focus-off alone invented a parked car")
        vehicle.observeParkingRoute(previousNames: ["Earphones"], currentNames: [], deviceUnavailable: true, at: origin)
        vehicle.observeParkingRoute(previousNames: ["Test car"], currentNames: [], deviceUnavailable: false, at: origin)
        XCTAssertTrue(captured.isEmpty)
        vehicle.observeParkingRoute(previousNames: ["Test car"], currentNames: [], deviceUnavailable: true, at: origin)
        vehicle.observeParkingRoute(previousNames: ["Test car"], currentNames: [], deviceUnavailable: true, at: origin.addingTimeInterval(10))
        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(vehicle.pending?.id, tripStop)
        vehicle.processPending(at: origin.addingTimeInterval(59))
        XCTAssertTrue(parked.isEmpty)
        XCTAssertTrue(trips.isEmpty)
        vehicle.processPending(at: origin.addingTimeInterval(60))
        XCTAssertEqual(parked.count, 1)
        XCTAssertEqual(trips.map(\.id), [tripStop], "Parking changed the existing trip's60s transition")
        vehicle.observeParkingRoute(previousNames: ["Test car"], currentNames: [], deviceUnavailable: true, at: origin.addingTimeInterval(70))
        XCTAssertEqual(captured.count, 1, "Duplicate old-device notification sampled a walking phone")
        vehicle.observeParkingRoute(previousNames: [], currentNames: ["Test car"], deviceUnavailable: false, at: origin.addingTimeInterval(80))
        vehicle.observeParkingRoute(previousNames: ["Test car"], currentNames: [], deviceUnavailable: true, at: origin.addingTimeInterval(100))
        XCTAssertEqual(captured.count, 2)
    }

    @MainActor
    func testMatchedRouteReturningBeforeConfirmationCancelsParking() {
        let vehicle = VehicleAutomation(defaults: .standard, fixture: true)
        vehicle.setMode(.bluetoothAndFocus); vehicle.setName("Test car")
        vehicle.parkingRouteIsGone = { false }
        var confirmed = 0, cancelled = 0
        vehicle.onParkingConfirmed = { _ in confirmed += 1 }
        vehicle.onParkingCancelled = { if $0 { cancelled += 1 } }
        vehicle.observeParkingRoute(previousNames: ["Test car"], currentNames: [], deviceUnavailable: true, at: origin)
        vehicle.processPending(at: origin.addingTimeInterval(60))
        XCTAssertEqual(confirmed, 0)
        XCTAssertEqual(cancelled, 1)
        XCTAssertNil(vehicle.pending, "Parking-only event started/stopped a trip")
    }

    private func transition() -> VehicleTransition { VehicleTransition(id: UUID(), connected: false, observedAt: origin) }
    private func point(latitude: Double = 0, age: Double = 0, accuracy: Double = 5, speed: Double = 0) -> TripPoint {
        TripPoint(timestamp: origin.addingTimeInterval(-age), latitude: latitude, longitude: 0, speedMPS: speed,
            altitude: 0, horizontalAccuracy: accuracy, heading: nil, verticalAccuracy: nil, accelerationMPS2: nil, isSegmentStart: false)
    }
}
