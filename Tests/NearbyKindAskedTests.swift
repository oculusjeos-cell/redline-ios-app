import XCTest
@testable import Redline

/// Search Nearby is offered only when the typed text asks for a kind of place. A place whose name merely has
/// such a word in it ("Millennium Park", "Joe's Coffee") is a place, and gets no Search Nearby row.
final class NearbyKindAskedTests: XCTestCase {
    func testKindsOfPlaceOfferTheRow() {
        let asks: [(String, String)] = [
            ("coffee", "Coffee"), ("gas", "Gas Stations"), ("pharmacy", "Pharmacies"), ("hotel", "Hotels"),
            ("parking", "Parking"), ("atm", "ATMs"), ("groceries", "Groceries"), ("car wash", "Car Washes"),
            ("smoke shop", "Smoke Shops"), ("gas station near me", "Gas Stations"), ("coffee shop", "Coffee"),
            ("best pizza", "Restaurants"), ("restaurants", "Restaurants"), ("Smoke Shops", "Smoke Shops"),
            ("  Coffee  ", "Coffee"), ("park", "Parks")
        ]
        for (text, title) in asks {
            XCTAssertEqual(NearbyKind.asked(by: text)?.title, title, "\"\(text)\"")
        }
    }

    func testNamedPlacesOfferNoRow() {
        for text in ["Millennium Park", "Joe's Coffee", "Bank of America Plaza", "Central Park", "Park Ave",
                     "pizza hut", "", "   ", "near me", "123 Main St"] {
            XCTAssertNil(NearbyKind.asked(by: text), "\"\(text)\" offered Search Nearby")
        }
    }

    func testAnUnfinishedLastWordStillAsks() {
        XCTAssertEqual(NearbyKind.asked(by: "cof")?.title, "Coffee")
        XCTAssertEqual(NearbyKind.asked(by: "gas sta")?.title, "Gas Stations")
        XCTAssertNil(NearbyKind.asked(by: "co"), "Two letters are too few to guess a kind")
        XCTAssertNil(NearbyKind.asked(by: "cof downtown"), "Only the last word may be unfinished")
    }
}
