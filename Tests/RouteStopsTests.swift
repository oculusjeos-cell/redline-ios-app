import CoreLocation
import MapKit
import XCTest
@testable import Redline

final class RouteStopsTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 41.88, longitude: -87.63)

    private func point(north: Double, east: Double = 0) -> CLLocationCoordinate2D {
        NavigationFixture.offset(origin, north: north, east: east)
    }

    private func leg(_ from: CLLocationCoordinate2D, _ to: CLLocationCoordinate2D, arrive: String) -> DrivingRoute.Leg {
        let meters = NavigationLine.distance(from, to)
        return DrivingRoute.Leg(coordinates: [from, to], distance: meters, expectedTravelTime: meters / 10,
                                name: "Test Street", steps: [("", nil, from, 0), (arrive, nil, to, meters)],
                                notices: ["Same notice"])
    }

    func testJoinedRouteDrivesEachLegAndNamesTheStop() throws {
        let stop = point(north: 400)
        let end = point(north: 400, east: 300)
        let route = try XCTUnwrap(DrivingRoute.joined([leg(origin, stop, arrive: "Arrive at Coffee"),
                                                       leg(stop, end, arrive: "Arrive at Home")],
                                                      stopTitles: ["Coffee"]))
        XCTAssertEqual(route.geometry.length, 700, accuracy: 3)
        XCTAssertEqual(route.distance, 700, accuracy: 3)
        XCTAssertEqual(route.expectedTravelTime, 70, accuracy: 1)
        XCTAssertEqual(route.stopEnds.count, 1)
        XCTAssertEqual(route.stopEnds[0], 400, accuracy: 3)
        XCTAssertEqual(route.notices, ["Same notice"])
        XCTAssertEqual(route.maneuvers.map(\.instruction), ["Stop at Coffee", "Arrive at Home"])
        XCTAssertFalse(route.maneuvers[0].isArrival, "Only the destination is the arrival")
        XCTAssertTrue(route.maneuvers[1].isArrival)
        XCTAssertEqual(route.maneuvers[0].meters, 400, accuracy: 20)
    }

    func testNoLegsIsNoRoute() {
        XCTAssertNil(DrivingRoute.joined([], stopTitles: []))
    }

    @MainActor
    func testAddingAndRemovingAStopRelaysThePreview() throws {
        let drive = DriveController(store: TripStore(inMemory: true), fixture: true)
        let navigation = DriveNavigation(drive: drive, fixture: true)
        navigation.route(to: NavigationFixture.place)
        let direct = try XCTUnwrap(navigation.selectedRoute)
        XCTAssertTrue(navigation.canAddStop)

        let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.8860, longitude: -87.6260)))
        item.name = "Coffee"
        let stop = NavigationPlace(item)
        navigation.addStop(stop)
        XCTAssertEqual(navigation.stops.map(\.title), ["Coffee"])
        let through = try XCTUnwrap(navigation.selectedRoute)
        XCTAssertNotEqual(through.id, direct.id)
        XCTAssertEqual(navigation.routes.count, 1)
        XCTAssertEqual(through.stopEnds.count, 1)

        navigation.removeStop(stop)
        XCTAssertTrue(navigation.stops.isEmpty)
        XCTAssertTrue(try XCTUnwrap(navigation.selectedRoute).stopEnds.isEmpty)

        navigation.addStop(stop)
        navigation.route(to: NavigationFixture.place)
        XCTAssertTrue(navigation.stops.isEmpty, "A new destination starts with no stops")
    }

    @MainActor
    func testNoMoreThanThreeStops() {
        let drive = DriveController(store: TripStore(inMemory: true), fixture: true)
        let navigation = DriveNavigation(drive: drive, fixture: true)
        navigation.route(to: NavigationFixture.place)
        for index in 0..<5 {
            let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.884 + Double(index) * 0.001, longitude: -87.626)))
            item.name = "Stop \(index)"
            navigation.addStop(NavigationPlace(item))
        }
        XCTAssertEqual(navigation.stops.count, DriveNavigation.maxStops)
        XCTAssertFalse(navigation.canAddStop)
    }
}
