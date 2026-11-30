import XCTest

/// The place card: Apple's name, category, phone and website, and Directions from Trips onto the Map.
/// Fixture data only; no network.
@MainActor
final class PlaceCardTests: XCTestCase {
    func testMapSearchOpensTheCardWithThePlaceDetails() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()

        let search = app.textFields["navigation.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        search.tap()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("Millennium Park")
        let result = app.buttons["navigation.destination.Millennium Park"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        result.tap()

        // The card opens first, filled from the fixture's point of interest.
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        let name = element("place.name")
        XCTAssertTrue(name.waitForExistence(timeout: 8), "The place card did not open")
        XCTAssertTrue(name.label.contains("Millennium Park"), "Card name: \(name.label)")
        XCTAssertTrue(element("place.category").waitForExistence(timeout: 6), "No category on the card")
        XCTAssertTrue(element("place.call").waitForExistence(timeout: 4), "No Call on the card")
        XCTAssertTrue(element("place.website").exists, "No Website on the card")
        XCTAssertTrue(element("place.directions").exists, "No Directions on the card")
        capture("27-Place card")
    }

    func testDirectionsFromAPlaceInTripsLayTheRouteOnTheMap() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()

        let tripsTab = app.tabBars.buttons["Trips"]
        XCTAssertTrue(tripsTab.waitForExistence(timeout: 12))
        tripsTab.tap()
        openFirstPlace(in: app)
        let directions = app.descendants(matching: .any).matching(identifier: "trips.place.directions").firstMatch
        XCTAssertTrue(directions.waitForExistence(timeout: 6), "No Directions under the place in Trips")
        directions.tap()
        XCTAssertTrue(app.buttons["navigation.start"].waitForExistence(timeout: 12), "Directions from Trips laid no route")
        XCTAssertTrue(app.tabBars.buttons["Map"].isSelected, "Directions did not switch to the Map tab")
        capture("28-Directions from Trips")
    }
}
