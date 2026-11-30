import XCTest

/// The app icon as the Home Screen draws it, for review.
@MainActor
final class AppIconTests: XCTestCase {
    func testHomeScreenShowsTheIcon() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = springboard.icons["Redline"]
        XCTAssertTrue(icon.waitForExistence(timeout: 10), "No Redline icon on the Home Screen")
        // A new app can land on a later page.
        for _ in 0..<4 where !icon.isHittable { springboard.swipeLeft() }
        XCTAssertTrue(icon.isHittable, "The Redline icon is not on a visible Home Screen page")
        _ = settles(within: 2) { false }
        capture("39-Home Screen icon")
    }
}
