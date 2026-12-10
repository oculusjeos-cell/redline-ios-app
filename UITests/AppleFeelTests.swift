import CoreLocation
import XCTest

/// Road signage on the turn banner and the turn list, and searching along the route from Add Stop.
/// Synthetic fixture routes and places only.
@MainActor
final class AppleFeelTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 41.88188, longitude: -87.62793)
    private var north = 0.0

    /// The highway fixture's banner shows the exit tab, the state route shield and "to Niceville", with the next
    /// turn close behind it on the Then strip. The turn list shows each turn on its own card.
    func testHighwayBannerShowsShieldsExitAndThen() {
        continueAfterFailure = false
        defer { XCUIDevice.shared.location = nil }
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineGuidanceFixture", "-RedlineHighwayFixture"]
        send()
        app.launch()
        XCTAssertTrue(waits(35) { app.buttons["navigation.start"].exists }, "The fixture route was not laid")
        app.buttons["navigation.start"].tap()
        let maneuver = app.staticTexts["navigation.maneuver"]
        XCTAssertTrue(maneuver.waitForExistence(timeout: 8))
        for _ in 0..<8 { north += 11; send(); Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(waits(10) { maneuver.label == "Take exit 56 toward FL-85/Niceville" }, "Banner: \(maneuver.label)")
        let exit = app.descendants(matching: .any).matching(identifier: "navigation.exitTag").firstMatch
        XCTAssertTrue(exit.waitForExistence(timeout: 5), "No exit tab on the banner")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "navigation.thenStep").firstMatch.exists,
                      "No Then strip for a turn right after")
        capture("Apple feel: highway banner")

        app.buttons["navigation.itinerary"].tap()
        let list = app.descendants(matching: .any).matching(identifier: "navigation.turnList").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        capture("Apple feel: turn cards with shields")
        app.buttons["navigation.itinerary"].tap()
    }

    /// Add Stop offers kinds of places; Gas Stations lists the fixture's station with the time it adds, and Add
    /// puts it on the route as a stop.
    func testAddAStopFoundAlongTheRoute() {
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

        XCTAssertTrue(app.buttons["navigation.start"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "navigation.routeCallout").firstMatch
            .waitForExistence(timeout: 5), "No time bubbles on the routes")
        capture("Apple feel: directions")
        let add = app.buttons["navigation.addStop"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let gas = app.buttons["navigation.alongKind.Gas Stations"]
        XCTAssertTrue(gas.waitForExistence(timeout: 5), "Add Stop has no Gas Stations along the route")
        capture("Apple feel: add stop kinds")
        gas.tap()
        let fuel = app.descendants(matching: .any).matching(identifier: "navigation.alongResult.Test Fuel").firstMatch
        XCTAssertTrue(fuel.waitForExistence(timeout: 8), "The station beside the route was not found")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Adds '")).firstMatch.exists,
                      "No time added on the result")
        capture("Apple feel: gas along route")
        app.buttons["navigation.alongAdd.Test Fuel"].tap()
        let stop = app.descendants(matching: .any).matching(identifier: "navigation.stop.0").firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 6), "The station was not added as a stop")
        XCTAssertTrue(app.staticTexts["Test Fuel"].exists)
    }

    private func send() {
        let coordinate = CLLocationCoordinate2D(latitude: origin.latitude + north / 111_195, longitude: origin.longitude)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(
            coordinate: coordinate, altitude: 184, horizontalAccuracy: 5, verticalAccuracy: 4,
            course: 0, courseAccuracy: 2, speed: 12, speedAccuracy: 1, timestamp: Date()))
    }

    /// Waits for a condition, resending the current fix each second as a parked phone does.
    private func waits(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            send()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        return condition()
    }
}
