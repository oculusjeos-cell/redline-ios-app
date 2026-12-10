import CoreLocation
import MapKit
import XCTest
@testable import Redline

final class RoadSignsTests: XCTestCase {
    func testExitTowardAStateRouteAndATown() {
        let sign = RoadSignage.read("Take exit 56 toward FL-85/Niceville")
        XCTAssertEqual(sign.exit, "Exit 56")
        XCTAssertEqual(sign.shields, [RoadShield(kind: .state, number: "85")])
        XCTAssertEqual(sign.caption, "to Niceville")
    }

    func testMergeOntoAnInterstateReadsItsDirectionAndPlace() {
        let sign = RoadSignage.read("Merge onto I-10 E toward Tallahassee")
        XCTAssertEqual(sign.shields, [RoadShield(kind: .interstate, number: "10")])
        XCTAssertEqual(sign.caption, "East to Tallahassee")
        XCTAssertNil(sign.exit)
    }

    func testRouteWithOnlyADirection() {
        let sign = RoadSignage.read("Turn right onto FL-85 S")
        XCTAssertEqual(sign.shields.first?.kind, .state)
        XCTAssertEqual(sign.caption, "South")
        XCTAssertEqual(RoadSignage.read("Keep left to stay on US-98 E").shields, [RoadShield(kind: .us, number: "98")])
    }

    func testCountyRouteWithAStreetName() {
        let sign = RoadSignage.read("Continue onto CR-189 / Log Lake Rd")
        XCTAssertEqual(sign.shields, [RoadShield(kind: .county, number: "189")])
        XCTAssertEqual(sign.caption, "Log Lake Rd")
    }

    func testRoundaboutExitIsAnOrdinal() {
        let sign = RoadSignage.read("At the roundabout, take the first exit onto Commons Dr W")
        XCTAssertEqual(sign.exit, "1st Exit")
        XCTAssertEqual(sign.caption, "Commons Dr W")
        XCTAssertTrue(sign.shields.isEmpty)
    }

    func testPlainStreetsAndPlacesKeepTheirNames() {
        XCTAssertEqual(RoadSignage.read("Turn right onto Monroe Street").caption, "Monroe Street")
        XCTAssertEqual(RoadSignage.read("Turn right toward Millennium Park").caption, "to Millennium Park")
        XCTAssertEqual(RoadSignage.read("Turn left onto Indian Bayou Trail").caption, "Indian Bayou Trail")
        XCTAssertTrue(RoadSignage.read("Turn left onto Indian Bayou Trail").shields.isEmpty)
    }

    func testInstructionsWithNoRoadFallBackToTheirWords() {
        for words in ["Arrive at Work", "Keep left at the fork", "Your destination is on the right"] {
            let sign = RoadSignage.read(words)
            XCTAssertNil(sign.caption, words)
            XCTAssertEqual(sign.line(for: words), words)
        }
    }

    func testShieldsOfEveryKind() {
        XCTAssertEqual(RoadSignage.shield(in: "I-35E N")?.0, RoadShield(kind: .interstate, number: "35E"))
        XCTAssertEqual(RoadSignage.shield(in: "US Hwy 90")?.0, RoadShield(kind: .us, number: "90"))
        XCTAssertEqual(RoadSignage.shield(in: "State Road 20 West")?.0, RoadShield(kind: .state, number: "20"))
        XCTAssertEqual(RoadSignage.shield(in: "State Road 20 West")?.1, "West")
        XCTAssertEqual(RoadSignage.shield(in: "TX-71 Toll")?.0, RoadShield(kind: .state, number: "71"))
        XCTAssertNil(RoadSignage.shield(in: "I St"))
        XCTAssertNil(RoadSignage.shield(in: "US-90 Frontage Road Extension"))
    }

    func testExitNumberWithALetter() {
        let sign = RoadSignage.read("Take exit 238A toward I-35 N")
        XCTAssertEqual(sign.exit, "Exit 238A")
        XCTAssertEqual(sign.shields, [RoadShield(kind: .interstate, number: "35")])
        XCTAssertEqual(sign.caption, "North")
    }
}

@MainActor
final class AlongRouteSearchTests: XCTestCase {
    /// A straight road north, 20 km long.
    private var line: NavigationLine {
        NavigationLine([.init(latitude: 40.0, longitude: -88.0), .init(latitude: 40.18, longitude: -88.0)])
    }

    private func item(_ name: String, latitude: Double, longitude: Double) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: latitude, longitude: longitude)))
        item.name = name
        return item
    }

    private var gas: NearbyKind { AlongRouteSearch.kinds.first { $0.title == "Gas Stations" }! }

    func testSamplesCoverTheRouteAheadOnly() {
        let samples = AlongRouteSearch.samples(along: line, from: 5_000)
        XCTAssertFalse(samples.isEmpty)
        XCTAssertLessThanOrEqual(samples.count, 7)
        for sample in samples {
            XCTAssertGreaterThan(sample.coordinate.latitude, 40.04, "A sample sits behind the car")
        }
    }

    func testPlacesBehindOrFarOffAreLeftOutAndNearOnesComeFirst() {
        let items = [
            item("Behind", latitude: 40.01, longitude: -88.0),
            item("Far off", latitude: 40.12, longitude: -87.9),
            item("Beside", latitude: 40.10, longitude: -88.001),
            item("A bit off", latitude: 40.08, longitude: -88.008),
            item("Beside", latitude: 40.10, longitude: -88.0011),
        ]
        let results = AlongRouteSearch.rank(items, kind: gas, line: line, progress: 5_000, routeSpeed: 20)
        XCTAssertEqual(results.map(\.place.title), ["Beside", "A bit off"])
        XCTAssertLessThan(results[0].added, results[1].added)
        XCTAssertGreaterThan(results[0].ahead, 5_000)
        XCTAssertEqual(results[0].addedText, "Adds 1 min")
    }
}
