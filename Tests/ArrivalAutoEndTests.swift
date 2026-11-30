import Foundation
import XCTest
@testable import Redline

/// Arrival shows "You have arrived" for `DriveNavigation.arrivalHoldSeconds`, then guidance finishes on its own.
/// The clock is injected, so nothing here waits for real time.
@MainActor
final class ArrivalAutoEndTests: XCTestCase {
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func guiding(_ clock: Clock) throws -> (DriveNavigation, DrivingRoute) {
        let drive = DriveController(store: TripStore(inMemory: true), fixture: true)
        let navigation = DriveNavigation(drive: drive, fixture: true, now: { clock.now })
        navigation.route(to: NavigationFixture.place)
        navigation.startNavigation()
        XCTAssertTrue(navigation.isNavigating)
        return (navigation, try XCTUnwrap(navigation.selectedRoute))
    }

    func testArrivalShowsBrieflyThenEndsGuidanceAndClearsTheRoute() throws {
        let clock = Clock()
        let start = clock.now
        let (navigation, route) = try guiding(clock)

        navigation.arrive(on: route)
        XCTAssertTrue(navigation.hasArrived)
        XCTAssertFalse(navigation.isNavigating, "Turn guidance and voice stop at arrival")
        XCTAssertNotNil(navigation.destination, "The arrived card names the destination during the hold")
        XCTAssertEqual(navigation.arrivalEndsAt, start.addingTimeInterval(DriveNavigation.arrivalHoldSeconds))
        XCTAssertNil(navigation.arrivalAutoEndedAt)
        XCTAssertTrue((5...10).contains(DriveNavigation.arrivalHoldSeconds))

        clock.now = start.addingTimeInterval(DriveNavigation.arrivalHoldSeconds - 0.1)
        navigation.finishArrivalIfDue()
        XCTAssertTrue(navigation.hasArrived, "Still inside the hold")
        XCTAssertNotNil(navigation.selectedRoute)

        clock.now = start.addingTimeInterval(DriveNavigation.arrivalHoldSeconds)
        navigation.finishArrivalIfDue()
        XCTAssertFalse(navigation.hasArrived)
        XCTAssertFalse(navigation.isNavigating)
        XCTAssertNil(navigation.destination)
        XCTAssertNil(navigation.selectedRoute)
        XCTAssertTrue(navigation.routes.isEmpty)
        XCTAssertNil(navigation.arrivalNote)
        XCTAssertNil(navigation.arrivalEndsAt)
        XCTAssertEqual(navigation.arrivalAutoEndedAt, clock.now)

        // Only once: a later check changes nothing.
        clock.now = clock.now.addingTimeInterval(60)
        navigation.finishArrivalIfDue()
        XCTAssertEqual(navigation.arrivalAutoEndedAt, start.addingTimeInterval(DriveNavigation.arrivalHoldSeconds))
    }

    func testANewRouteOrEndDuringTheHoldIsNeverClearedLater() throws {
        let clock = Clock()
        let start = clock.now
        let (navigation, route) = try guiding(clock)
        navigation.arrive(on: route)

        // A new place picked during the hold replaces the arrival; the old deadline must not clear it.
        clock.now = start.addingTimeInterval(3)
        navigation.route(to: NavigationFixture.place)
        XCTAssertFalse(navigation.hasArrived)
        XCTAssertNil(navigation.arrivalEndsAt)
        clock.now = start.addingTimeInterval(30)
        navigation.finishArrivalIfDue()
        XCTAssertNotNil(navigation.destination)
        XCTAssertNotNil(navigation.selectedRoute)
        XCTAssertNil(navigation.arrivalAutoEndedAt)

        // End tapped during a second hold finishes it at once and leaves nothing pending.
        navigation.startNavigation()
        let second = try XCTUnwrap(navigation.selectedRoute)
        navigation.arrive(on: second)
        XCTAssertNotNil(navigation.arrivalEndsAt)
        navigation.endNavigation()
        navigation.clearRoute()
        XCTAssertNil(navigation.arrivalEndsAt)
        XCTAssertFalse(navigation.hasArrived)
        navigation.finishArrivalIfDue()
        XCTAssertNil(navigation.arrivalAutoEndedAt, "End by hand is not an automatic end")
    }

    func testComingBackToTheAppFinishesAnArrivalThatFellDueWhileAway() throws {
        let clock = Clock()
        let start = clock.now
        let (navigation, route) = try guiding(clock)
        navigation.arrive(on: route)
        navigation.sceneChanged(active: false)

        clock.now = start.addingTimeInterval(DriveNavigation.arrivalHoldSeconds + 120)
        navigation.sceneChanged(active: true)
        XCTAssertFalse(navigation.hasArrived)
        XCTAssertNil(navigation.destination)
        XCTAssertEqual(navigation.arrivalAutoEndedAt, clock.now)
    }
}
