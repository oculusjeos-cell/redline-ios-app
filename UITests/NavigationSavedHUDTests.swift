import CoreLocation
import UIKit
import XCTest

@MainActor
final class NavigationSavedHUDTests: XCTestCase {
    func testDroppedPinSavesLocallyAndCannotReplaceActiveGuidance() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        XCTAssertTrue(app.textFields["navigation.searchField"].waitForExistence(timeout: 12))
        let map = app.descendants(matching: .any).matching(identifier: "navigation.map").firstMatch
        XCTAssertTrue(map.exists)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.55)).press(forDuration: 0.8)
        let coordinate = app.staticTexts["navigation.pinCoordinates"]
        XCTAssertTrue(coordinate.waitForExistence(timeout: 5))
        let selectedCoordinate = coordinate.label
        XCTAssertEqual(selectedCoordinate.split(separator: ",").count, 2)
        XCTAssertTrue(app.buttons["navigation.pinDirections"].isEnabled)
        capture("Polish dropped pin exact coordinate and actions")
        app.buttons["navigation.savePin"].tap()
        let name = app.textFields["saved.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "Pin Save did not reach the shared local editor")
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (name.value as? String ?? "").count))
        name.typeText("Synthetic dropped pin")
        app.buttons["saved.save"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        openSaved(app)
        let saved = savedRow(app, named: "Synthetic dropped pin")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        openDirections(to: saved, in: app)
        app.buttons["navigation.start"].tap()
        XCTAssertTrue(openTripControls(app))
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.55)).press(forDuration: 0.8)
        XCTAssertTrue(coordinate.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["navigation.pinDirections"].isEnabled, "A pin must not replace active guidance")
        XCTAssertTrue(app.buttons["navigation.savePin"].isEnabled)
        capture("Polish active guidance pin keeps Directions disabled")
        app.buttons["Done"].tap()
        XCTAssertTrue(openTripControls(app))
        let receipt = XCTAttachment(string: "First dropped pin displayed exact coordinate: \(selectedCoordinate). Shared Save completed; a second pin could not replace active guidance.")
        receipt.name = "Dropped pin rendered action receipt"; receipt.lifetime = .keepAlways; add(receipt)
    }

    func testInlineLocalFirstSaveReopenAndHUDRecoveryPreserveRoute() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["navigation.saved"].exists, "Saved belongs inside the expanded drawer")
        field.tap()
        field.typeText("Union")
        let visited = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "navigation.local.")).firstMatch
        XCTAssertTrue(visited.waitForExistence(timeout: 8), "Cached recorded endpoint did not appear inline")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "navigation.inlineResults").firstMatch.exists)
        XCTAssertFalse(app.navigationBars["Destination"].exists)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        field.typeText("Millennium Park")
        let result = app.buttons["navigation.destination.Millennium Park"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        capture("Polish inline search local-first and Apple results")
        result.tap()
        // Save is on the place card. The route panel has no Save.
        let save = app.buttons["place.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "The place card showed no Save")
        save.tap()
        let name = app.textFields["saved.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (name.value as? String ?? "").count))
        name.typeText("UI test favorite")
        app.buttons["saved.save"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        openSaved(app)
        let favorite = savedRow(app, named: "UI test favorite")
        XCTAssertTrue(favorite.waitForExistence(timeout: 5))
        capture("Polish Saved favorite persisted")
        openDirections(to: favorite, in: app)
        XCTAssertFalse(app.buttons["place.save"].exists, "The route panel has no Save")
        app.buttons["navigation.start"].tap()
        XCTAssertFalse(app.buttons["navigation.saved"].exists)
        XCTAssertFalse(field.exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "navigation.maneuver").firstMatch.exists)
        XCTAssertFalse(app.buttons["navigation.pause"].exists, "Pause shows at rest: the bar keeps only the figures")
        XCTAssertTrue(openTripControls(app))
        app.buttons["navigation.pause"].tap()
        let resume = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "navigation.pause", "Resume guidance")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertFalse(field.exists, "Paused guidance replaces destination search with the turn banner")
        XCTAssertFalse(app.buttons["navigation.saved"].exists, "Paused guidance still has an active route")
        app.buttons["navigation.more"].tap()
        app.buttons["Hide HUD"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["navigation.layers"].exists)
        XCTAssertFalse(resume.exists)
        XCTAssertFalse(app.tabBars.buttons["Map"].isHittable)
        XCTAssertTrue(app.buttons["navigation.more"].isHittable)
        XCTAssertEqual(app.buttons["navigation.more"].value as? String, "HUD hidden")
        capture("Polish hidden HUD clean map with recovery")
        app.buttons["navigation.more"].tap()
        app.buttons["Show HUD"].tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertFalse(field.exists)
        XCTAssertEqual(app.buttons["navigation.more"].value as? String, "HUD visible")
        XCTAssertTrue(resume.exists, "HUD toggle reset the paused route")
        XCTAssertTrue(app.tabBars.buttons["Map"].isHittable)
        app.buttons["navigation.end"].tap()
        app.buttons["End navigation"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        openSaved(app)
    }

    func testAnalogNeedleAndDigitsFollowSimulatedSpeedAndDeceleration() throws {
        continueAfterFailure = false
        defer { XCUIDevice.shared.location = nil }
        send(speed: 0, north: 0)
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineGuidanceFixture", "-navigation.postedLimits", "NO", "-navigation.liveAlerts", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["navigation.start"].waitForExistence(timeout: 20))
        app.buttons["navigation.start"].tap()
        // The fix sent before launch can be stale by now on a slow simulator.
        send(speed: 0, north: 0)
        let speed = app.descendants(matching: .any).matching(identifier: "navigation.speed").firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["navigation.speedLimit"].exists, "An unavailable limit must not show a sign or placeholder")
        XCTAssertTrue(waitSpeed(speed, in: 0...2))
        let idle = try settledNeedle(speed) { _ in true }
        capture("Polish speed zero needle and smaller digits")
        send(speed: 24, north: 30)
        XCTAssertTrue(waitSpeed(speed, in: 40...65))
        let moving = try settledNeedle(speed) { $0 > idle + 0.06 }
        XCTAssertGreaterThan(moving, idle + 0.06, "Needle did not respond to the same live speed shown in digits")
        capture("Polish speed acceleration needle")
        app.buttons["navigation.more"].tap()
        app.buttons["Hide HUD"].tap()
        XCTAssertTrue(speed.waitForNonExistence(timeout: 5))
        send(speed: 4, north: 32)
        let map = app.descendants(matching: .any).matching(identifier: "navigation.map").firstMatch
        XCTAssertTrue(map.exists)
        map.swipeLeft()
        app.buttons["navigation.more"].tap()
        app.buttons["Show HUD"].tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        XCTAssertTrue(waitSpeed(speed, in: 3...15))
        let slower = try settledNeedle(speed) { $0 < moving - 0.04 }
        XCTAssertLessThan(slower, moving - 0.04, "Needle did not follow deceleration")
        capture("Polish speed deceleration needle")
        send(speed: 0, north: 32)
        XCTAssertTrue(waitSpeed(speed, in: 0...2))
        let stopped = try settledNeedle(speed) { abs($0 - idle) < 0.02 }
        capture("Polish speed stopped returns neutral")
        let data = XCTAttachment(string: "normalized red needle centroids: idle=\(idle), moving=\(moving), slower=\(slower), stopped=\(stopped); final accessible speed=\(speed.value ?? "nil")")
        data.name = "Analog real-speed rendered measurements"; data.lifetime = .keepAlways; add(data)
    }

    private func openSaved(_ app: XCUIApplication) {
        // A place or pin panel stays in the drawer after Save; clearing it brings the places list back.
        let clear = app.buttons["navigation.clearRoute"]
        if clear.exists && clear.isHittable { clear.tap() }
        let manage = app.buttons["navigation.saved"]
        if !manage.exists {
            let handle = app.buttons["navigation.drawerHandle"]
            XCTAssertTrue(handle.waitForExistence(timeout: 5))
            handle.tap()
        }
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        manage.tap()
    }

    /// A row of the Saved sheet itself. The same names also appear in the drawer underneath the sheet,
    /// so the query is scoped to the sheet's own row identifiers.
    private func savedRow(_ app: XCUIApplication, named name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "saved.place.", name)).firstMatch
    }

    /// The last simulated fix. The app drops a fix older than 14 s, so each wait re-sends it with a new time.
    private var lastFix = (speed: 0.0, north: 0.0)

    private func send(speed: Double, north: Double) {
        lastFix = (speed, north)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 41.88188 + north / 111_195, longitude: -87.62793),
            altitude: 180, horizontalAccuracy: 5, verticalAccuracy: 4, course: 0, courseAccuracy: 2,
            speed: speed, speedAccuracy: 1, timestamp: Date()))
    }
    private func waitSpeed(_ element: XCUIElement, in range: ClosedRange<Double>) -> Bool {
        send(speed: lastFix.speed, north: lastFix.north)
        let predicate = NSPredicate { _, _ in
            guard let value = element.value as? String, let first = value.split(separator: " ").first,
                  let mph = Double(first) else { return false }
            return range.contains(mph)
        }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 8) == .completed
    }
    private func needleX(_ shot: XCUIScreenshot) throws -> Double {
        let image = try XCTUnwrap(shot.image.cgImage)
        let width = image.width, height = image.height
        let data = try XCTUnwrap(NSMutableData(length: width * height * 4))
        let context = try XCTUnwrap(CGContext(data: data.mutableBytes, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.bytes.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, count = 0.0
        for y in 0..<height { for x in 0..<width {
            let offset = (y * width + x) * 4
            let red = Int(bytes[offset]), green = Int(bytes[offset + 1]), blue = Int(bytes[offset + 2])
            if red > 150 && red > green * 3 / 2 && red > blue * 3 / 2 { sum += Double(x) / Double(width); count += 1 }
        } }
        guard count > 5 else { throw NSError(domain: "NeedlePixels", code: 1) }
        return sum / count
    }
    private func settledNeedle(_ element: XCUIElement, accepts: @escaping (Double) -> Bool) throws -> Double {
        send(speed: lastFix.speed, north: lastFix.north)
        var previous: Double?
        var result: Double?
        let predicate = NSPredicate { _, _ in
            guard let value = try? self.needleX(element.screenshot()) else { return false }
            defer { previous = value }
            if let previous, abs(value - previous) < 0.01, accepts(value) { result = value; return true }
            return false
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 8), .completed,
                       "The actual rendered needle did not settle at the expected real-speed state")
        return try XCTUnwrap(result)
    }
}
