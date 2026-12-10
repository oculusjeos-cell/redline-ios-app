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

        // The route with highways is no longer offered while a route without them exists.
        XCTAssertEqual(navigation.routes.map(\.name), ["Columbus Drive"])
        navigation.avoidHighways = false
        let currentPrimary = try XCTUnwrap(navigation.routes.first)
        XCTAssertEqual(currentPrimary.name, "Michigan Avenue")
        navigation.selectRoute(currentPrimary)
        navigation.startNavigation()
        XCTAssertTrue(navigation.isNavigating)
        navigation.avoidTolls = true
        XCTAssertEqual(navigation.selectedRoute?.id, currentPrimary.id, "Guidance kept its chosen route")
        XCTAssertEqual(navigation.routeAvoidanceWarning(for: currentPrimary), "This route includes tolls.")
    }

    func testAvoidTollsMarksTollRoutesAndChoosesATollFreeOne() throws {
        let routes = NavigationFixture.routes
        let tolled = try XCTUnwrap(routes.first)
        let free = try XCTUnwrap(routes.last)
        XCTAssertTrue(tolled.hasTolls)
        XCTAssertFalse(free.hasTolls)
        // Like Apple Maps, toll routes are still offered, marked, but never chosen while a free one exists.
        XCTAssertEqual(RouteAvoidance(highways: false, tolls: true).allowed(routes).count, routes.count)
        XCTAssertEqual(RouteAvoidance(highways: false, tolls: true).preferredRoute(in: routes)?.id, free.id)
        // With hiding on, they are left out while a free one exists, and kept when every route has tolls.
        RouteAvoidance.hidesAvoided = true
        defer { RouteAvoidance.hidesAvoided = false }
        XCTAssertEqual(RouteAvoidance(highways: false, tolls: true).allowed(routes).map(\.id), [free.id])
        XCTAssertEqual(RouteAvoidance(highways: false, tolls: false).allowed(routes).count, routes.count)
        XCTAssertEqual(RouteAvoidance(highways: false, tolls: true).allowed([tolled]).map(\.id), [tolled.id])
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

final class RerouteHeadingTests: XCTestCase {
    func testBearingAndDifference() {
        let a = CLLocationCoordinate2D(latitude: 30.40, longitude: -86.60)
        let north = CLLocationCoordinate2D(latitude: 30.41, longitude: -86.60)
        let east = CLLocationCoordinate2D(latitude: 30.40, longitude: -86.59)
        XCTAssertEqual(RerouteHeading.bearing(from: a, to: north), 0, accuracy: 0.5)
        XCTAssertEqual(RerouteHeading.bearing(from: a, to: east), 90, accuracy: 0.5)
        XCTAssertEqual(RerouteHeading.difference(350, 10), 20, accuracy: 0.001)
        XCTAssertEqual(RerouteHeading.difference(90, 270), 180, accuracy: 0.001)
    }

    func testUTurnRouteIsNotForward() {
        let start = CLLocationCoordinate2D(latitude: 30.40, longitude: -86.60)
        let south = CLLocationCoordinate2D(latitude: 30.39, longitude: -86.60)
        let north = CLLocationCoordinate2D(latitude: 30.41, longitude: -86.60)
        let backwards = NavigationLine([start, south])
        let forwards = NavigationLine([start, north])
        XCTAssertFalse(RerouteHeading.continuesForward(backwards, heading: 0))
        XCTAssertTrue(RerouteHeading.continuesForward(forwards, heading: 0))
    }

    func testPointAheadFollowsHeading() {
        let start = CLLocationCoordinate2D(latitude: 30.40, longitude: -86.60)
        let ahead = RerouteHeading.pointAhead(of: start, heading: 90, speed: 15)
        XCTAssertEqual(RerouteHeading.bearing(from: start, to: ahead), 90, accuracy: 1)
        XCTAssertEqual(CLLocation(latitude: start.latitude, longitude: start.longitude)
            .distance(from: CLLocation(latitude: ahead.latitude, longitude: ahead.longitude)), 105, accuracy: 5)
    }

    func testMergedAddsOnlyRoutesThatAreANewWay() throws {
        let routes = NavigationFixture.routes
        let merged = RouteAvoidance.merged([routes[1]], adding: routes)
        XCTAssertEqual(merged.count, 2, "The same route asked for twice must be listed once")
        XCTAssertEqual(merged.first?.id, routes[1].id)
    }
}
