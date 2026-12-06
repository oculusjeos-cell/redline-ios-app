import CoreLocation
import Foundation
import XCTest
@testable import Redline

final class TripRoadControlsTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 30, longitude: -84)

    func testKeepsControlsFacingTheTripAndDropsCrossStreetStops() {
        // A trip driving north for 1 km.
        let points = (0...50).map { index -> TripPoint in
            let coordinate = NavigationFixture.offset(origin, north: Double(index) * 20, east: 0)
            return TripPoint(timestamp: Date(timeIntervalSince1970: Double(index)), latitude: coordinate.latitude,
                             longitude: coordinate.longitude, speedMPS: 12, altitude: 0, horizontalAccuracy: 4, heading: 0,
                             verticalAccuracy: nil, accelerationMPS2: nil, isSegmentStart: index == 0)
        }
        let facing = control(1, north: 400, headings: [0])
        let oncoming = control(2, north: 500, headings: [180])
        let crossStreet = control(3, north: 600, headings: [90, 270])
        let offRoute = control(4, north: 700, east: 150, headings: [0])
        let signal = control(5, north: 800, kind: .trafficSignal, headings: [0, 180])
        let duplicate = control(6, north: 405, headings: [0])
        let kept = TripRoadControls.passed([signal, crossStreet, facing, oncoming, offRoute, duplicate], along: points)
        XCTAssertEqual(kept.map(\.id), [1, 5])
        XCTAssertTrue(TripRoadControls.passed([facing], along: []).isEmpty)
    }

    func testQueryAsksForControlsAndTheirRoadsInSnappedBoxes() {
        let query = TripRoadControls.query([.init(south: 30.001, west: -84.002, north: 30.010, east: -83.998)], serverTimeout: 20)
        XCTAssertTrue(query.contains(#"node[highway~"^(stop|traffic_signals)$"](30.001,-84.002,30.010,-83.998);"#))
        XCTAssertTrue(query.contains("way(bn.c)[highway]"))
        XCTAssertTrue(query.hasPrefix("[out:json][timeout:20];"))
    }

    func testNearbySearchDefaultsToFiftyMiles() {
        let defaults = UserDefaults(suiteName: "TripRoadControlsTests.radius")!
        defaults.removePersistentDomain(forName: "TripRoadControlsTests.radius")
        XCTAssertEqual(NearbyRadius.miles(in: defaults), 50)
        defaults.set(10, forKey: NearbyRadius.key)
        XCTAssertEqual(NearbyRadius.miles(in: defaults), 10)
        defaults.set(7, forKey: NearbyRadius.key)
        XCTAssertEqual(NearbyRadius.miles(in: defaults), 50, "A value that is not a choice falls back to the default")
    }

    func testBrowseLookupCoversTheThreeByThreeTilesAroundTheMap() {
        let center = CLLocationCoordinate2D(latitude: 30.3955, longitude: -86.4249)
        let tiles = BrowseRoadControls.block(around: center)
        XCTAssertEqual(tiles.count, 9)
        let box = try? XCTUnwrap(BrowseRoadControls.box(covering: tiles))
        XCTAssertEqual(box?.south ?? 0, 30.38, accuracy: 1e-9)
        XCTAssertEqual(box?.north ?? 0, 30.41, accuracy: 1e-9)
        XCTAssertEqual(box?.west ?? 0, -86.44, accuracy: 1e-9)
        XCTAssertEqual(box?.east ?? 0, -86.41, accuracy: 1e-9)
    }

    private func control(_ id: Int64, north: Double, east: Double = 0, kind: NavigationRoadControl.Kind = .stop,
                         headings: [Double]) -> NavigationRoadControl {
        NavigationRoadControl(id: id, kind: kind, coordinate: NavigationFixture.offset(origin, north: north, east: east),
                              applicableHeadings: headings, directionKnown: true, roadIDs: [10])
    }
}
