import CoreLocation
import XCTest
@testable import Redline

final class UsualRouteTests: XCTestCase {
    /// A drive west along the coast, then north: Destin to Milton the coastal way.
    private func coastal(offset: Double = 0) -> [CLLocationCoordinate2D] {
        let west = stride(from: -86.50, through: -86.90, by: -0.02).map { CLLocationCoordinate2D(latitude: 30.40 + offset, longitude: $0) }
        let north = stride(from: 30.42, through: 30.63, by: 0.02).map { CLLocationCoordinate2D(latitude: $0, longitude: -86.90 + offset) }
        return west + north
    }

    /// The same trip the inland way: north first, then west along the interstate.
    private func inland(offset: Double = 0) -> [CLLocationCoordinate2D] {
        let north = stride(from: 30.40, through: 30.62, by: 0.02).map { CLLocationCoordinate2D(latitude: $0, longitude: -86.50 + offset) }
        let west = stride(from: -86.52, through: -86.90, by: -0.02).map { CLLocationCoordinate2D(latitude: 30.63 + offset, longitude: $0) }
        return north + west
    }

    func testTheWayTakenMostOftenIsUsual() throws {
        let usual = try XCTUnwrap(UsualRoute.usualPath(among: [coastal(), inland(), inland(offset: 0.001), inland(offset: -0.001)]))
        XCTAssertTrue(UsualRoute.sameWay(usual, inland()))
        XCTAssertFalse(UsualRoute.sameWay(usual, coastal()))
    }

    func testOneDriveIsNotAHabit() {
        XCTAssertNil(UsualRoute.usualPath(among: [coastal(), inland()]))
        XCTAssertNil(UsualRoute.usualPath(among: []))
    }

    func testViaPointsSitOnTheUsualPath() throws {
        let path = inland()
        let points = UsualRoute.viaPoints(on: path)
        XCTAssertEqual(points.count, 2)
        let line = NavigationLine(path)
        for point in points { XCTAssertLessThan(try XCTUnwrap(line.match(point)).offsetFromLine, 5) }
    }

    func testTripsCountOnlyFromHereToThere() {
        let path = inland()
        let origin = path[0]
        let destination = path[path.count - 1]
        XCTAssertTrue(UsualRoute.trip(path, from: origin, to: destination))
        XCTAssertFalse(UsualRoute.trip(path, from: destination, to: origin))
        XCTAssertFalse(UsualRoute.trip(path, from: origin, to: CLLocationCoordinate2D(latitude: 30.70, longitude: -86.90)))
    }

    func testABuiltRouteWithADetourLoopIsRejected() {
        let path = inland()
        XCTAssertTrue(UsualRoute.follows(inland(offset: 0.0005), usual: path))
        // Snapped to the far side of a divided road: drives past, turns around and comes back.
        let index = path.count / 2
        let loop = Array(path[...index]) + [CLLocationCoordinate2D(latitude: 30.63, longitude: -86.40),
                                            CLLocationCoordinate2D(latitude: 30.63, longitude: -86.30)].reversed()
            + Array(path[index...])
        XCTAssertFalse(UsualRoute.follows(loop, usual: path))
        XCTAssertFalse(UsualRoute.follows(coastal(), usual: path))
    }

    func testEarlyOrLateWaitsForSomeOfTheTrip() {
        XCTAssertFalse(DriveNavigation.paceIsKnown(elapsed: 20, driven: 150, length: 85_000))
        XCTAssertFalse(DriveNavigation.paceIsKnown(elapsed: 600, driven: 1_000, length: 85_000))
        XCTAssertFalse(DriveNavigation.paceIsKnown(elapsed: 120, driven: 6_000, length: 85_000))
        XCTAssertTrue(DriveNavigation.paceIsKnown(elapsed: 400, driven: 5_000, length: 85_000))
        XCTAssertTrue(DriveNavigation.paceIsKnown(elapsed: 300, driven: 900, length: 8_000))
    }

    func testLiveTimeComesFromTheOptionOnTheRoadAhead() {
        let ahead = inland()
        let length = NavigationLine(ahead).length
        let tollWay = (coastal(), NavigationLine(coastal()).length, 3_000.0)
        let sameRoad = (inland(offset: 0.0005), length, 4_200.0)
        XCTAssertEqual(DriveNavigation.liveMatch([tollWay, sameRoad], ahead: ahead, remaining: length), 4_200)
        XCTAssertNil(DriveNavigation.liveMatch([tollWay], ahead: ahead, remaining: length))
    }
}
