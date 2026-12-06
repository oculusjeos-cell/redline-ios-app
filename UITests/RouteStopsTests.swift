import XCTest

@MainActor
final class RouteStopsTests: XCTestCase {
    /// The route panel adds a stop from its own search, numbers it, lays one route through it and takes it off.
    func testAddAStopThenRemoveIt() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("Millennium Park")
        let result = app.buttons["navigation.destination.Millennium Park"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        openDirections(to: result, in: app)
        XCTAssertFalse(app.buttons["place.save"].exists, "The route panel has no Save")

        let add = app.buttons["navigation.addStop"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "The route panel has no Add stop")
        add.tap()
        let stopField = app.textFields["navigation.stopSearchField"]
        XCTAssertTrue(stopField.waitForExistence(timeout: 5))
        XCTAssertTrue(settles(within: 5) { stopField.hasKeyboardFocus }, "The stop search did not take the keyboard")
        stopField.typeText("coffee")
        let coffee = app.buttons["navigation.destination.Test Coffee"]
        XCTAssertTrue(coffee.waitForExistence(timeout: 8))
        coffee.tap()
        let before = app.buttons["navigation.stopBefore"].firstMatch
        XCTAssertTrue(before.waitForExistence(timeout: 5), "Adding a stop did not ask before or after the destination")
        XCTAssertTrue(app.buttons["navigation.stopAfter"].firstMatch.exists)
        capture("43-Stop before or after")
        before.tap()
        XCTAssertTrue(stopField.waitForNonExistence(timeout: 5))

        let stop = app.descendants(matching: .any).matching(identifier: "navigation.stop.0").firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "The stop is not listed on the route panel")
        XCTAssertTrue(app.staticTexts["Test Coffee"].exists)
        XCTAssertTrue(settles(within: 5) { app.buttons["navigation.start"].isEnabled }, "No route through the stop")
        capture("42-Route with a stop")

        app.buttons["navigation.stop.remove.0"].tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["navigation.addStop"].exists)
    }

    /// Choosing After drives to the first destination on the way and ends the trip at the new place.
    func testAddAStopAfterTheDestination() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("Millennium Park")
        let result = app.buttons["navigation.destination.Millennium Park"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        openDirections(to: result, in: app)

        let add = app.buttons["navigation.addStop"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let stopField = app.textFields["navigation.stopSearchField"]
        XCTAssertTrue(stopField.waitForExistence(timeout: 5))
        stopField.typeText("coffee")
        let coffee = app.buttons["navigation.destination.Test Coffee"]
        XCTAssertTrue(coffee.waitForExistence(timeout: 8))
        coffee.tap()
        let after = app.buttons["navigation.stopAfter"].firstMatch
        XCTAssertTrue(after.waitForExistence(timeout: 5))
        after.tap()
        XCTAssertTrue(stopField.waitForNonExistence(timeout: 5))

        let stop = app.descendants(matching: .any).matching(identifier: "navigation.stop.0").firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "The old destination is not listed as the stop on the way")
        XCTAssertTrue(app.staticTexts["Millennium Park"].exists)
        XCTAssertTrue(settles(within: 5) { app.buttons["navigation.start"].isEnabled }, "No route through the stop")
    }
}

private extension XCUIElement {
    var hasKeyboardFocus: Bool { (value(forKey: "hasKeyboardFocus") as? Bool) ?? false }
}
