import Foundation
import MapKit
import XCTest
@testable import Redline

final class RouteAvoidanceTests: XCTestCase {
    func testMapKitPreferencesApplyIndependentlyToPreviewsAndReroutes() {
        let request = MKDirections.Request()
        RouteAvoidance(highways: true, tolls: false).configure(request, reroute: false)
        XCTAssertEqual(request.highwayPreference, .avoid)
        XCTAssertEqual(request.tollPreference, .any)
        XCTAssertTrue(request.requestsAlternateRoutes)

        RouteAvoidance(highways: false, tolls: true).configure(request, reroute: true)
        XCTAssertEqual(request.highwayPreference, .any)
        XCTAssertEqual(request.tollPreference, .avoid)
        XCTAssertTrue(request.requestsAlternateRoutes)

        RouteAvoidance(highways: false, tolls: false).configure(request, reroute: true)
        XCTAssertEqual(request.highwayPreference, .any)
        XCTAssertEqual(request.tollPreference, .any)
        XCTAssertFalse(request.requestsAlternateRoutes)
    }

    func testSelectionPrefersComplianceAndKeepsAppleOrderWhenEveryRouteConflicts() throws {
        let routes = NavigationFixture.routes
        let primary = try XCTUnwrap(routes.first)
        let alternate = try XCTUnwrap(routes.last)
        let partial = DrivingRoute(polyline: alternate.polyline, distance: alternate.distance,
                                   expectedTravelTime: alternate.expectedTravelTime, name: "Tolled route",
                                   steps: [], notices: [], hasTolls: true)
        let avoidance = RouteAvoidance(highways: true, tolls: true)
        XCTAssertTrue(primary.hasHighways)
        XCTAssertTrue(primary.hasTolls)
        XCTAssertNil(avoidance.warning(for: alternate))
        XCTAssertEqual(avoidance.preferredRoute(in: routes)?.id, alternate.id)
        XCTAssertEqual(avoidance.preferredRoute(in: [primary, partial])?.id, primary.id)
        XCTAssertEqual(avoidance.warning(for: primary), "This route includes highways and tolls.")
        XCTAssertEqual(avoidance.warning(for: partial), "This route includes tolls.")
    }

    @MainActor
    func testChangingPreviewPreferencesInvalidatesOldRoutesAndKeepsChosenActiveRoute() throws {
        let drive = DriveController(store: TripStore(inMemory: true), fixture: true)
        let navigation = DriveNavigation(drive: drive, fixture: true)
        let destination = NavigationFixture.place
        navigation.route(to: destination)
        let oldRoute = try XCTUnwrap(navigation.selectedRoute)
        XCTAssertEqual(oldRoute.name, "Michigan Avenue")

        navigation.avoidHighways = true
        XCTAssertEqual(navigation.destination?.id, destination.id)
        let newRoute = try XCTUnwrap(navigation.selectedRoute)
        XCTAssertEqual(newRoute.name, "Columbus Drive")
        navigation.selectRoute(oldRoute)
        XCTAssertEqual(navigation.selectedRoute?.id, newRoute.id)

        let currentPrimary = try XCTUnwrap(navigation.routes.first)
        navigation.selectRoute(currentPrimary)
        XCTAssertEqual(navigation.routeAvoidanceWarning(for: currentPrimary), "This route includes highways.")
        navigation.startNavigation()
        XCTAssertTrue(navigation.isNavigating)
        navigation.avoidTolls = true
        XCTAssertEqual(navigation.selectedRoute?.id, currentPrimary.id)
        XCTAssertEqual(navigation.routeAvoidanceWarning(for: currentPrimary), "This route includes highways and tolls.")
    }

    @MainActor
    func testPreferencesDefaultOffAndSurviveNewNavigationInstance() throws {
        let suite = "Redline.RouteAvoidanceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let drive = DriveController(store: TripStore(inMemory: true), defaults: defaults, fixture: true)
        let navigation = DriveNavigation(drive: drive, defaults: defaults)
        XCTAssertFalse(navigation.avoidHighways)
        XCTAssertFalse(navigation.avoidTolls)
        navigation.avoidTolls = true

        let reopened = DriveNavigation(drive: drive, defaults: defaults)
        XCTAssertFalse(reopened.avoidHighways)
        XCTAssertTrue(reopened.avoidTolls)
        reopened.avoidHighways = true
        reopened.avoidTolls = false

        let changed = DriveNavigation(drive: drive, defaults: defaults)
        XCTAssertTrue(changed.avoidHighways)
        XCTAssertFalse(changed.avoidTolls)
    }
}
