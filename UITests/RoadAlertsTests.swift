import XCTest

/// Road alerts on a fixture route: no network. The fixture puts one Mapbox crash 420 m ahead.
@MainActor
final class RoadAlertsTests: XCTestCase {
    func testBannerLeadsWithTheRoadAlertAheadAndDeveloperOptionsHoldTheToken() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture", "-RedlineRoadAlertFixture"]
        app.launch()

        let search = app.textFields["navigation.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        search.tap()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("Millennium Park")
        let destination = app.buttons["navigation.destination.Millennium Park"]
        XCTAssertTrue(destination.waitForExistence(timeout: 8))
        openDirections(to: destination, in: app)
        app.buttons["navigation.start"].tap()
        XCTAssertTrue(app.staticTexts["navigation.maneuver"].waitForExistence(timeout: 7))

        // The banner leads with the crash ahead and says how far, ahead of the route's own notice.
        let banner = app.buttons["navigation.alerts"]
        XCTAssertTrue(banner.waitForExistence(timeout: 6), "No alert banner while guiding")
        XCTAssertTrue(settles(within: 6) { banner.label.hasPrefix("Crash") }, "Banner label: \(banner.label)")
        let value = banner.value as? String ?? ""
        XCTAssertTrue(value.hasSuffix("miles ahead"), "Banner distance: \(value)")
        // Credits live in Settings: nothing links out from the map.
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "navigation.osmCredit").firstMatch.exists)
        capture("25-Road alert ahead")

        // The token field stays hidden until Developer options is turned on. The tab bar hides while a route
        // is driven, so guidance is paused first.
        XCTAssertTrue(openTripControls(app))
        app.buttons["navigation.pause"].tap()
        let settingsTab = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 5), "No tab bar while paused")
        capture("34-Paused guidance, tab bar back")
        settingsTab.tap()
        let developer = app.switches["settings.developerOptions"]
        for _ in 0..<10 where !(developer.exists && developer.isHittable) { app.swipeUp() }
        XCTAssertTrue(developer.exists, "No Developer options switch in Settings")
        XCTAssertFalse(app.secureTextFields["settings.developer.token"].exists, "Token field shown with Developer options off")
        developer.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let token = app.secureTextFields["settings.developer.token"]
        for _ in 0..<4 where !token.exists { app.swipeUp() }
        XCTAssertTrue(token.waitForExistence(timeout: 4), "Token field missing with Developer options on")
        capture("26-Developer token field")
    }
}
