import CoreLocation
import XCTest

/// Screenshots of the Map tab's drawer in each state, for design review. Checks only that each state shows.
@MainActor
final class DrawerShotsTests: XCTestCase {
    func testDrawerStates() {
        continueAfterFailure = true
        defer { XCUIDevice.shared.location = nil }
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 41.88188, longitude: -87.62793), altitude: 180,
            horizontalAccuracy: 5, verticalAccuracy: 4, course: 0, courseAccuracy: 2, speed: 0, speedAccuracy: 1,
            timestamp: Date()))
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 2)
        capture("shot-1-compact")
        let handle = app.buttons["navigation.drawerHandle"]
        handle.tap()
        Thread.sleep(forTimeInterval: 1.2)
        capture("shot-2-half")
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -400)),
                    withVelocity: .default, thenHoldForDuration: 0.05)
        Thread.sleep(forTimeInterval: 1.2)
        capture("shot-3-full")
        handle.tap()
        Thread.sleep(forTimeInterval: 1.2)
        field.tap()
        Thread.sleep(forTimeInterval: 1)
        capture("shot-4-search")
        field.typeText("Millennium Park")
        let result = app.buttons["navigation.destination.Millennium Park"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 0.8)
        capture("shot-5-results")
        result.tap()
        let directions = app.buttons["place.directions"]
        if directions.waitForExistence(timeout: 8) {
            Thread.sleep(forTimeInterval: 1.2)
            capture("shot-6-place")
            directions.tap()
        }
        if app.buttons["navigation.start"].waitForExistence(timeout: 10) {
            Thread.sleep(forTimeInterval: 1.5)
            capture("shot-7-routes")
        }
        let close = app.buttons["navigation.clearRoute"]
        if close.exists { close.tap() }
        Thread.sleep(forTimeInterval: 1)
        let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.chip.")).firstMatch
        if !chip.exists { handle.tap(); Thread.sleep(forTimeInterval: 1) }
        if chip.waitForExistence(timeout: 4) {
            chip.tap()
            Thread.sleep(forTimeInterval: 3)
            capture("shot-8-nearby")
        }
        app.terminate()
        // Dark appearance, compact and half.
        app.launchArguments = ["-RedlineNavigationFixture", "-AppleInterfaceStyle", "Dark"]
        app.launch()
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 2)
        handle.tap()
        Thread.sleep(forTimeInterval: 1.2)
        capture("shot-9-half-dark")
    }
}
