import CoreLocation
import XCTest
@testable import Redline

final class HEREDataTests: XCTestCase {
    func testDecodesFlexiblePolyline() throws {
        // The reference example from HERE's flexible polyline specification.
        let points = try XCTUnwrap(FlexiblePolyline.decode("BFoz5xJ67i1B1B7PzIhaxL7Y"))
        XCTAssertEqual(points.count, 4)
        XCTAssertEqual(points[0].latitude, 50.10228, accuracy: 0.000001)
        XCTAssertEqual(points[0].longitude, 8.69821, accuracy: 0.000001)
        XCTAssertEqual(points[3].latitude, 50.09878, accuracy: 0.000001)
        XCTAssertEqual(points[3].longitude, 8.68752, accuracy: 0.000001)
        XCTAssertNil(FlexiblePolyline.decode("!!"))
    }

    func testSplitsSpansIntoLimitSegments() {
        let line = (0..<5).map { CLLocationCoordinate2D(latitude: 30.4 + Double($0) * 0.001, longitude: -86.6) }
        let spans: [[String: Any]] = [["offset": 0, "maxSpeed": 13.4112], ["offset": 2], ["offset": 3, "speedLimit": 20.1168]]
        let segments = HERESpeedLimits.segments(polyline: line, spans: spans)
        XCTAssertEqual(segments.map(\.mph), [30, 45])
        XCTAssertEqual(segments[0].points.count, 3)
        XCTAssertEqual(segments[1].points.count, 2)
    }

    @MainActor
    func testCacheFindsLimitOnTheRoadAndDirection() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("here-\(UUID().uuidString).json")
        let cache = HERELimitCache(file: file)
        let north = HERELimitSegment(points: [[30.4000, -86.6000], [30.4010, -86.6000]], mph: 45)
        cache.store([north])
        let onRoad = CLLocationCoordinate2D(latitude: 30.4005, longitude: -86.60005)
        XCTAssertEqual(cache.limit(at: onRoad, heading: 2), 45)
        XCTAssertNil(cache.limit(at: onRoad, heading: 180), "Driven the other way, the stored direction does not apply")
        XCTAssertNil(cache.limit(at: CLLocationCoordinate2D(latitude: 30.4005, longitude: -86.5990), heading: 0))
        XCTAssertEqual(HERELimitCache(file: file).limit(at: onRoad, heading: nil), 45, "Kept on disk for later drives")
        try? FileManager.default.removeItem(at: file)
    }

    @MainActor
    func testCacheFindsALongStraightRoadInATileWithoutPoints() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("here-\(UUID().uuidString).json")
        let cache = HERELimitCache(file: file)
        cache.store([HERELimitSegment(points: [[30.4005, -86.6400], [30.4005, -86.6000]], mph: 55)])
        XCTAssertEqual(cache.limit(at: CLLocationCoordinate2D(latitude: 30.4006, longitude: -86.6215), heading: 90), 55)
        try? FileManager.default.removeItem(at: file)
    }

    func testParkingPrefersThePlacesOwnLot() {
        let place = CLLocationCoordinate2D(latitude: 30.40, longitude: -86.60)
        let candidates = [
            ParkingFinder.Candidate(name: "City Garage", coordinate: .init(latitude: 30.4003, longitude: -86.60), entrance: nil, source: "Apple Maps"),
            ParkingFinder.Candidate(name: "Target Parking", coordinate: .init(latitude: 30.4012, longitude: -86.60),
                                    entrance: .init(latitude: 30.4011, longitude: -86.6002), source: "HERE"),
            ParkingFinder.Candidate(name: "Target Far Lot", coordinate: .init(latitude: 30.41, longitude: -86.60), entrance: nil, source: "HERE"),
        ]
        let spot = ParkingFinder.choose(candidates, for: "Target", near: place)
        XCTAssertEqual(spot?.name, "Target Parking")
        XCTAssertEqual(spot?.entrance.latitude ?? 0, 30.4011, accuracy: 0.00001)
        XCTAssertEqual(spot?.belongsToPlace, true)
        XCTAssertEqual(ParkingFinder.choose(Array(candidates.prefix(1)), for: "Walmart", near: place)?.name, "City Garage")
        XCTAssertNil(ParkingFinder.choose([candidates[2]], for: "Target", near: place))
    }

    func testHEREKeyShape() {
        XCTAssertNotNil(HEREKey.normalized("  abcDEF123_-abcDEF123_-abcDEF123_-abcDEF12 "))
        XCTAssertNil(HEREKey.normalized("short"))
        XCTAssertNil(HEREKey.normalized("has spaces in the middle of the key text"))
    }
}
