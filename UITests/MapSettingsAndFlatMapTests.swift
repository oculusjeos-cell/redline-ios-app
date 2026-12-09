import XCTest

/// Settings route defaults, the 3D map switch in More (at rest and while guiding), and the place card at the
/// largest text size. Fixture data only; the screenshots are for review.
@MainActor
final class MapSettingsAndFlatMapTests: XCTestCase {
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func search(_ text: String, in app: XCUIApplication) -> XCUIElement {
        let search = app.textFields["navigation.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        search.tap()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText(text)
        let result = app.buttons["navigation.destination.\(text)"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        return result
    }

    /// A place window follows the finger down to its header and back, keeps the place while tucked, and its
    /// glass X closes it back to Search.
    func testPlaceWindowTucksToItsHeaderAndClosesWithItsX() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        search("Millennium Park", in: app).tap()
        let directions = app.buttons["place.directions"]
        XCTAssertTrue(directions.waitForExistence(timeout: 8))
        XCTAssertTrue(settles(within: 4) { directions.isHittable })
        let handle = app.buttons["navigation.drawerHandle"]
        func drag(by distance: CGFloat) {
            let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .default, thenHoldForDuration: 0.05)
        }
        drag(by: 220)
        XCTAssertTrue(settles(within: 4) { !directions.isHittable }, "Dragging down did not tuck the place")
        let close = app.buttons["navigation.clearRoute"]
        XCTAssertTrue(close.exists && close.isHittable, "The tucked place lost its header")
        capture("Place tucked")
        drag(by: -220)
        XCTAssertTrue(settles(within: 4) { directions.isHittable }, "Dragging up did not bring the place back")
        close.tap()
        XCTAssertTrue(app.textFields["navigation.searchField"].waitForExistence(timeout: 5), "The X did not close the place")
    }

    /// Off a route the map shows mapped signals on the streets around where it is looked at, not only ahead
    /// of the car.
    func testBrowsingMapShowsMappedSignalsAround() {
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture", "-RedlineBrowseControlsFixture"]
        app.launch()
        let signals = app.descendants(matching: .any).matching(identifier: "navigation.roadControl.trafficSignal")
        XCTAssertTrue(settles(within: 8) { signals.count >= 2 }, "The browsing map showed \(signals.count) mapped signals")
        capture("Browsing map signals")
    }

    func testSettingsHoldTheRouteDefaultsAndTheThreeDMap() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let highways = element("settings.route.avoidHighways", in: app)
        for _ in 0..<10 where !(highways.exists && highways.isHittable) { app.swipeUp() }
        XCTAssertTrue(highways.exists, "No Avoid highways default in Settings")
        XCTAssertTrue(element("settings.route.avoidTolls", in: app).exists, "No Avoid tolls default in Settings")
        XCTAssertTrue(element("settings.map.3D", in: app).exists, "No 3D map setting in Settings")
        capture("29-Settings map and routes")
    }

    /// Sign in with Apple is offered in Settings, optional, near the top.
    func testSettingsOffersOptionalSignInWithApple() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let signIn = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'settings.sync.signIn' OR label CONTAINS[c] 'Sign in with Apple'")).firstMatch
        for _ in 0..<6 where !signIn.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(signIn.exists, "No Sign in with Apple in Settings")
        XCTAssertFalse(app.buttons["settings.sync.signOut"].exists, "Nobody is signed in by default")
        capture("42-Settings iCloud sync")
    }

    func testCreditsPageIsPlainText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let credits = element("settings.credits", in: app)
        for _ in 0..<12 where !(credits.exists && credits.isHittable) { app.swipeUp() }
        XCTAssertTrue(credits.isHittable, "No Credits row in Settings")
        credits.tap()
        XCTAssertTrue(app.navigationBars["Credits"].waitForExistence(timeout: 6), "Credits page did not open")
        XCTAssertTrue(element("settings.credits.OpenStreetMap", in: app).waitForExistence(timeout: 4), "OpenStreetMap credit missing")
        XCTAssertEqual(app.links.count, 0, "Credits page must not link out")
        capture("41-Settings Credits")
    }

    func testThreeDMapOffAtRestAndWhileGuiding() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        XCTAssertTrue(app.textFields["navigation.searchField"].waitForExistence(timeout: 12))
        app.buttons["navigation.more"].tap()
        var toggle = element("navigation.map3D", in: app)
        if !toggle.waitForExistence(timeout: 4) {
            toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "3D map")).firstMatch
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 4), "No 3D map switch in the More menu")
        toggle.tap()
        // Let the menu close and the camera settle flat before the screenshot.
        _ = settles(within: 3) { false }
        capture("30-Map with 3D off at rest")

        openDirections(to: search("Millennium Park", in: app), in: app)
        app.buttons["navigation.start"].tap()
        XCTAssertTrue(app.staticTexts["navigation.maneuver"].waitForExistence(timeout: 7))
        _ = settles(within: 3) { false }
        // The whole car arrow stays above the trip bar with the flat camera too (run 46541188857 drew its foot under it).
        let car = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "navigation.marker", "Your location")).firstMatch
        let tripBar = app.descendants(matching: .any).matching(identifier: "navigation.tripBar").firstMatch
        XCTAssertTrue(car.waitForExistence(timeout: 5), "No car marker while guiding")
        XCTAssertTrue(tripBar.exists, "No trip bar while guiding")
        let clear = settles(within: 5) { car.frame.maxY < tripBar.frame.minY }
        capture("31-Guidance with 3D off")
        XCTAssertTrue(clear, "Trip bar covers the car with 3D off: car \(car.frame.maxY), bar \(tripBar.frame.minY)")
    }

    func testPlaceCardAtTheLargestTextSize() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        search("Millennium Park", in: app).tap()
        let name = element("place.name", in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 8), "The place card did not open")
        XCTAssertTrue(element("place.directions", in: app).waitForExistence(timeout: 6), "No Directions on the card")
        capture("32-Place card, largest text")
    }
}
