import XCTest

/// Helpers every UI test shares.
@MainActor
extension XCTestCase {
    /// Keeps a screenshot of the whole screen with the test's results.
    func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Opens Pause, End and Add stop under the in-route bar when they are tucked away. True once End shows.
    @discardableResult
    func openTripControls(_ app: XCUIApplication, timeout: TimeInterval = 8) -> Bool {
        let end = app.buttons["navigation.end"]
        if end.exists && end.isHittable { return true }
        let handle = app.buttons["navigation.tripHandle"]
        guard handle.waitForExistence(timeout: timeout) else { return false }
        if end.exists && end.isHittable { return true }
        handle.tap()
        return end.waitForExistence(timeout: 4)
    }

    /// Polls until `condition` holds, so a check or capture sees a settled screen and not the frame at touch up.
    func settles(within timeout: TimeInterval = 8, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if condition() { return true }
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    /// A new place opens its info first, as in Apple Maps; a saved place goes straight to the route. Taps the
    /// place, then the info's Directions when it shows, and waits for the route's Start. Every test that routes
    /// to a chosen place goes through here.
    func openDirections(to place: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        place.tap()
        let directions = app.buttons["place.directions"]
        let start = app.buttons["navigation.start"]
        XCTAssertTrue(settles(within: 10) { directions.exists || start.exists }, "Neither the place info nor a route appeared",
                      file: file, line: line)
        if !start.exists { directions.tap() }
        XCTAssertTrue(start.waitForExistence(timeout: 10), "Directions laid no route", file: file, line: line)
    }

    /// Trips opens on places. Opens the first one, so its trips are listed.
    func openFirstPlace(in app: XCUIApplication) {
        let place = app.descendants(matching: .any).matching(identifier: "trips.place").firstMatch
        // The logbook card leads the list; at very large type the places start below the screen.
        if !place.waitForExistence(timeout: 4) { raiseLogbook(in: app) }
        if !place.waitForExistence(timeout: 3) {
            for _ in 0..<5 where !place.exists && app.collectionViews.firstMatch.exists {
                app.collectionViews.firstMatch.swipeUp()
            }
        }
        XCTAssertTrue(place.waitForExistence(timeout: 8), "Trips listed no place")
        place.tap()
    }

    /// Drags the Trips logbook sheet up by its title so the list has most of the screen.
    func raiseLogbook(in app: XCUIApplication) {
        let title = app.staticTexts["Logbook"].firstMatch
        guard title.waitForExistence(timeout: 3) else { return }
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
        start.press(forDuration: 0.05, thenDragTo: top)
    }
}
