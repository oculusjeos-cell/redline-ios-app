import CoreLocation
import XCTest
@testable import Redline

final class RouteTollsTests: XCTestCase {
    func testParseSumsFaresAndReadsTollPoints() throws {
        let object: [String: Any] = ["routes": [["sections": [["tolls": [
            ["tollSystem": "Florida Turnpike",
             "fares": [["price": ["type": "value", "currency": "USD", "value": 1.25], "paymentMethods": ["transponder"]],
                       ["price": ["type": "value", "currency": "USD", "value": 2.10], "paymentMethods": ["cash"]]],
             "tollCollectionLocations": [["name": "Garcon Point Bridge", "location": ["lat": 30.48, "lng": -87.09]]]],
            ["tollSystem": "SR 87",
             "fares": [["price": ["type": "value", "currency": "USD", "value": 0.75]]]],
        ]]]]]]
        let tolls = try XCTUnwrap(HERETolls.parse(object))
        XCTAssertEqual(tolls.low ?? 0, 2.0, accuracy: 0.001)
        XCTAssertEqual(tolls.high ?? 0, 2.85, accuracy: 0.001)
        XCTAssertEqual(tolls.costText, "$2.00–2.85")
        XCTAssertEqual(tolls.points.count, 1)
        XCTAssertEqual(tolls.points.first?.name, "Garcon Point Bridge")
        XCTAssertEqual(tolls.points.first?.priceText("USD"), "$1.25–2.10")
    }

    func testNoTollsIsNil() {
        XCTAssertNil(HERETolls.parse(["routes": [["sections": [["summary": [:]]]]]]))
    }
}
