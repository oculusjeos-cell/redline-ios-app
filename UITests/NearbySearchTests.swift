import XCTest

/// Search Nearby on fixture data: typed kinds offer a "Search Nearby" row and nearby places, quick keys open a
/// category, and the list, its pins and the place card share the Map drawer. No Apple request is made.
@MainActor
final class NearbySearchTests: XCTestCase {
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        XCTAssertTrue(app.textFields["navigation.searchField"].waitForExistence(timeout: 12))
        return app
    }

    private func focusSearch(in app: XCUIApplication) -> XCUIElement {
        let search = app.textFields["navigation.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        // One tap only: a second tap raises the AutoFill callout over the first quick key.
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: search)], timeout: 8), .completed)
        return search
    }

    private func clear(_ field: XCUIElement) {
        let text = field.value as? String ?? ""
        guard !text.isEmpty, text != field.placeholderValue else { return }
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
    }

    func testTypedKindsOfferSearchNearbyAndNearbyPlaces() {
        continueAfterFailure = true  // Report every kind in one run.
        let app = launch()
        let field = focusSearch(in: app)
        let kinds = [("coffee", "Coffee"), ("gas", "Gas Stations"), ("pharmacy", "Pharmacies"), ("hotel", "Hotels"),
                     ("parking", "Parking"), ("atm", "ATMs"), ("groceries", "Groceries"), ("car wash", "Car Washes"),
                     ("smoke shop", "Smoke Shops")]
        for (term, title) in kinds {
            clear(field)
            field.typeText(term)
            let row = element("search.nearbyRow", in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 6), "No Search Nearby row for \(term)")
            XCTAssertEqual(row.label, "\(title), Search Nearby", "Row for \(term)")
            let first = element("search.result.0", in: app)
            XCTAssertTrue(first.waitForExistence(timeout: 6), "No nearby place for \(term)")
            XCTAssertTrue(first.label.contains("Harbor") && first.label.contains("mi"), "First place for \(term): \(first.label)")
            if term == "coffee" { capture("38-Typed coffee with Search Nearby") }
        }

        // An ordinary place name gets no nearby row.
        clear(field)
        field.typeText("Millennium Park")
        XCTAssertTrue(app.buttons["navigation.destination.Millennium Park"].waitForExistence(timeout: 8))
        XCTAssertFalse(element("search.nearbyRow", in: app).exists, "Millennium Park offered Search Nearby")
    }

    func testNearbyListPinsAndPlaceCardShareTheDrawer() {
        continueAfterFailure = false
        let app = launch()
        let field = focusSearch(in: app)
        field.typeText("coffee")
        let row = element("search.nearbyRow", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        row.tap()

        let list = element("search.nearbyList", in: app)
        XCTAssertTrue(list.waitForExistence(timeout: 8), "The nearby list did not open")
        XCTAssertTrue(element("search.result.5", in: app).waitForExistence(timeout: 6), "The list has fewer than six places")
        XCTAssertEqual(element("search.nearbyCount", in: app).label, "6 places nearby")
        XCTAssertFalse(app.textFields["navigation.searchField"].exists, "Search stayed open over the nearby list")
        XCTAssertTrue(element("search.pin", in: app).waitForExistence(timeout: 6), "No result pins on the map")
        capture("35-Nearby list and pins")

        element("search.result.0", in: app).tap()
        let name = element("place.name", in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 8), "The place card did not open from the list")
        XCTAssertEqual(name.label, "Harbor Coffee")
        XCTAssertTrue(element("place.directions", in: app).waitForExistence(timeout: 6), "No Directions on the card")
        capture("36-Place card from nearby")

        app.buttons["navigation.clearRoute"].tap()
        XCTAssertTrue(list.waitForExistence(timeout: 6), "Closing the card did not return to the list")
        app.buttons["search.nearbyClose"].tap()
        XCTAssertTrue(app.textFields["navigation.searchField"].waitForExistence(timeout: 6), "Search did not come back")
    }

    func testQuickKeysOpenACategory() {
        continueAfterFailure = false
        let app = launch()
        _ = focusSearch(in: app)
        let gas = element("search.chip.gas", in: app)
        XCTAssertTrue(gas.waitForExistence(timeout: 6), "No quick keys under the empty search field")
        capture("37-Search with quick keys")
        gas.tap()
        let title = element("search.nearbyTitle", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 8), "The gas quick key opened no list")
        XCTAssertEqual(title.label, "Gas Stations")
    }
}
