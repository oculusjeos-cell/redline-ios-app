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
        XCTAssertTrue(place.waitForExistence(timeout: 8), "Trips listed no place")
        place.tap()
    }
}
