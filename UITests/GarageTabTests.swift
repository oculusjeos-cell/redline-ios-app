import XCTest

@MainActor
final class GarageTabTests: XCTestCase {
    /// Garage replaces Atlas in the tab bar: add a car, see its card, its odometer and the OBD link.
    func testAddCarShowsCardAndAdapterLink() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        let garageTab = app.tabBars.buttons["Garage"]
        XCTAssertTrue(garageTab.waitForExistence(timeout: 12))
        XCTAssertFalse(app.tabBars.buttons["Atlas"].exists)
        garageTab.tap()
        XCTAssertTrue(app.navigationBars["Garage"].waitForExistence(timeout: 5))
        let add = app.buttons["garage.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        capture("Garage first look")
        add.tap()
        let name = app.textFields["garage.editor.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("328i")
        app.buttons["garage.editor.save"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["328i"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["garage.edit"].exists)
        capture("Garage car card")
        let connect = app.buttons["garage.obd.connect"]
        for _ in 0..<4 where !connect.isHittable { app.swipeUp() }
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        let odometer = app.descendants(matching: .any).matching(identifier: "garage.odometer").firstMatch
        for _ in 0..<4 where !odometer.exists { app.swipeUp() }
        XCTAssertTrue(odometer.waitForExistence(timeout: 5))
        capture("Garage odometer and car link")
    }
}
